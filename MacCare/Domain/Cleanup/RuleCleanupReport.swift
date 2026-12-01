import Foundation

/// Items in a scan result that match cleanup rules, grouped by rule.
///
/// Built from the scan tree alone, so it reads nothing from disk. Package contents are never
/// listed. Items inside another listed item are left out, so nothing is counted twice.
struct RuleCleanupReport: Sendable {
    struct Item: Identifiable, Sendable {
        let node: FileNode
        let path: String
        let ruleID: String
        let safety: CleanupSafety
        /// Why this item's rating differs from its rule's, if it does.
        let note: String?
        /// Apps that use this item. MacCare warns if one is running.
        let appBundleIDs: [String]
        /// The item, or a folder it's inside, is hidden.
        let isHidden: Bool

        var id: String { path }
        var name: String { node.name }
        var allocatedSize: Int64 { node.allocatedSize }
        var modificationDate: Date? { node.modificationDate }
        var url: URL { URL(filePath: path, directoryHint: node.isContainer ? .isDirectory : .notDirectory) }
        var folderPath: String { (path as NSString).deletingLastPathComponent }

        var selectedItem: SelectedItem {
            let item = SelectedItem(node: node, url: url)
            return SelectedItem(
                identity: item.identity, name: item.name, category: item.category,
                allocatedSize: item.allocatedSize, isSizeKnown: true, isHidden: isHidden
            )
        }
    }

    struct Group: Identifiable, Sendable {
        let rule: CleanupRule
        /// Largest first.
        let items: [Item]

        var id: String { rule.id }
        var totalBytes: Int64 { items.reduce(0) { $0 + $1.allocatedSize } }
    }

    let resultID: UUID
    let generatedAt: Date
    /// Largest first. Rules that found nothing are left out.
    let groups: [Group]
    /// Folders the rules look in that the scan didn't include, relative to the home folder.
    let unscannedLocations: [String]
    let homePath: String

    var items: [Item] { groups.flatMap(\.items) }
    var itemCount: Int { groups.reduce(0) { $0 + $1.items.count } }
    var totalBytes: Int64 { groups.reduce(0) { $0 + $1.totalBytes } }

    func bytes(rated safety: CleanupSafety) -> Int64 {
        items.filter { $0.safety == safety }.reduce(0) { $0 + $1.allocatedSize }
    }

    /// A folder for display, with the home folder shown as “~”.
    func displayPath(_ path: String) -> String {
        if path == homePath { return "~" }
        return PathNormalizer.isDescendant(path, of: homePath) ? "~" + path.dropFirst(homePath.count) : path
    }

    /// Builds the report on a background thread. Checks for cancellation as it goes.
    @concurrent
    static func build(
        result: ScanResult,
        rules: [CleanupRule],
        homeDirectory: URL,
        claimedElsewhere: [CleanupRule] = [],
        now: Date = Date()
    ) async throws -> RuleCleanupReport {
        try make(result: result, rules: rules, homeDirectory: homeDirectory, claimedElsewhere: claimedElsewhere, now: now)
    }

    /// - Parameter claimedElsewhere: Rules from another module. Items in the places they look are
    ///   left out, so each item appears in one module only.
    static func make(
        result: ScanResult,
        rules: [CleanupRule],
        homeDirectory: URL,
        claimedElsewhere: [CleanupRule] = [],
        now: Date = Date()
    ) throws -> RuleCleanupReport {
        let homePath = PathNormalizer.normalizedPath(homeDirectory)
        var builder = Builder(result: result, homePath: homePath, now: now)
        builder.claimed = Set(claimedElsewhere.flatMap(\.anchoredPaths).map { builder.absolute($0) })

        for rule in rules {
            try Task.checkCancellation()
            switch rule.location {
            case .inside(let bases, let depth):
                for base in bases {
                    guard let (node, isHidden) = builder.locate(base) else { continue }
                    builder.collect(rule, inside: node, path: builder.absolute(base), isHidden: isHidden, depth: max(1, depth))
                }
            case .folders(let paths):
                for path in paths {
                    guard let (node, isHidden) = builder.locate(path) else { continue }
                    builder.add(node, path: builder.absolute(path), rule: rule, isHidden: isHidden)
                }
            case .project:
                break
            }
        }
        try builder.findProjects(rules.filter {
            if case .project = $0.location { return true }
            return false
        })

        let unscanned = rules.flatMap(\.anchoredPaths).filter { !builder.isScanned(builder.absolute($0)) }
        var seen = Set<String>()
        return RuleCleanupReport(
            resultID: result.id,
            generatedAt: now,
            groups: builder.groups(in: rules),
            unscannedLocations: unscanned.filter { seen.insert($0).inserted },
            homePath: homePath
        )
    }

    /// Folders that hold installed dependencies. Projects inside them belong to the dependency, so
    /// they're never searched.
    static let dependencyFolderNames: Set<String> = ["node_modules", "Pods", "Carthage", "vendor", "bower_components"]
}

private struct Builder {
    let result: ScanResult
    let rootPath: String
    let homePath: String
    let now: Date
    var claimed: Set<String> = []
    private var itemsByRule: [String: [RuleCleanupReport.Item]] = [:]
    private var paths = Set<String>()

    init(result: ScanResult, homePath: String, now: Date) {
        self.result = result
        rootPath = result.rootURL.path
        self.homePath = homePath
        self.now = now
    }

    func absolute(_ homeRelative: String) -> String {
        homeRelative.isEmpty ? homePath : ScanFileIndex.join(homePath, homeRelative)
    }

    func isScanned(_ path: String) -> Bool {
        path == rootPath || PathNormalizer.isDescendant(path, of: rootPath)
    }

    /// The ordinary folder at a home-relative path in the scan, and whether it's hidden.
    /// Packages are never opened.
    func locate(_ homeRelative: String) -> (FileNode, Bool)? {
        let path = absolute(homeRelative)
        guard isScanned(path) else { return nil }
        var node = result.root
        var isHidden = false
        guard path != rootPath else { return (node, isHidden) }
        let relative = rootPath == "/" ? path.dropFirst() : path.dropFirst(rootPath.count + 1)
        for component in relative.split(separator: "/") {
            guard let child = node.children.first(where: { $0.name == component && $0.kind == .directory }) else { return nil }
            isHidden = isHidden || child.flags.contains(.hidden)
            node = child
        }
        return (node, isHidden)
    }

    mutating func collect(_ rule: CleanupRule, inside folder: FileNode, path: String, isHidden: Bool, depth: Int) {
        for child in folder.children {
            let childPath = ScanFileIndex.join(path, child.name)
            let childHidden = isHidden || child.flags.contains(.hidden)
            if depth > 1 {
                guard child.kind == .directory else { continue }
                collect(rule, inside: child, path: childPath, isHidden: childHidden, depth: depth - 1)
            } else if rule.admits(child) {
                add(child, path: childPath, rule: rule, isHidden: childHidden)
            }
        }
    }

    mutating func add(_ node: FileNode, path: String, rule: CleanupRule, isHidden: Bool) {
        guard node.allocatedSize > 0, node.kind != .symlink, !node.flags.contains(.otherVolume) else { return }
        guard !claimed.contains(path), !claimed.contains(where: { PathNormalizer.isDescendant(path, of: $0) }) else { return }
        guard paths.insert(path).inserted else { return }

        var safety = rule.safety
        var note: String?
        switch rule.rateItem?(node.name) ?? .standard {
        case .standard: break
        case .exclude: return
        case .rated(let rating, let reason):
            safety = rating
            note = reason
        }
        if let recent = rule.recentChange, recent.safety > safety,
           Self.newestChange(in: node) > now.addingTimeInterval(-recent.within) {
            safety = recent.safety
            note = recent.note
        }
        let appIDs = rule.appBundleIDs + (rule.itemNameIsBundleID ? [node.name] : [])
        itemsByRule[rule.id, default: []].append(RuleCleanupReport.Item(
            node: node, path: path, ruleID: rule.id, safety: safety, note: note, appBundleIDs: appIDs, isHidden: isHidden
        ))
    }

    /// The latest modification date in `node` and everything inside it. A Safari download is a
    /// package whose own date doesn't change while the file inside it grows.
    private static func newestChange(in node: FileNode) -> Date {
        node.children.reduce(node.sortDate) { max($0, newestChange(in: $1)) }
    }

    /// One walk over the scan's ordinary folders, looking for project folders. Never enters the
    /// Library folder, hidden folders, packages, other volumes or dependency folders.
    mutating func findProjects(_ rules: [CleanupRule]) throws {
        let targets: [(rule: CleanupRule, folderName: String, markers: [String])] = rules.compactMap {
            if case .project(let name, let markers) = $0.location { return ($0, name, markers) }
            return nil
        }
        guard !targets.isEmpty else { return }
        let libraryPath = homePath + "/Library"
        guard rootPath != libraryPath, !PathNormalizer.isDescendant(rootPath, of: libraryPath) else { return }
        let names = Set(targets.map(\.folderName))

        var stack: [(node: FileNode, path: String)] = [(result.root, rootPath)]
        var visited = 0
        while let (folder, path) = stack.popLast() {
            visited += 1
            if visited % 5_000 == 0 { try Task.checkCancellation() }

            var matched = Set<String>()
            let candidates = folder.children.filter { $0.kind == .directory && names.contains($0.name) }
            if !candidates.isEmpty {
                let files = Set(folder.children.filter { $0.kind == .file || $0.kind == .symlink }.map(\.name))
                for child in candidates {
                    guard let target = targets.first(where: { $0.folderName == child.name && $0.markers.contains(where: files.contains) }) else { continue }
                    add(child, path: ScanFileIndex.join(path, child.name), rule: target.rule, isHidden: child.flags.contains(.hidden))
                    matched.insert(child.name)
                }
            }

            for child in folder.children where child.kind == .directory {
                guard !matched.contains(child.name),
                      !child.flags.contains(.hidden),
                      !child.flags.contains(.otherVolume),
                      !RuleCleanupReport.dependencyFolderNames.contains(child.name) else { continue }
                let childPath = ScanFileIndex.join(path, child.name)
                guard childPath != libraryPath else { continue }
                stack.append((child, childPath))
            }
        }
    }

    /// Groups in `rules` order, then largest first. Items inside another listed item are dropped.
    func groups(in rules: [CleanupRule]) -> [RuleCleanupReport.Group] {
        let containers = Set(itemsByRule.values.joined().filter(\.node.isContainer).map(\.path))
        func isNested(_ path: String) -> Bool {
            var current = (path as NSString).deletingLastPathComponent
            while current.count > 1 {
                if containers.contains(current) { return true }
                current = (current as NSString).deletingLastPathComponent
            }
            return false
        }

        return rules
            .compactMap { rule -> RuleCleanupReport.Group? in
                let items = (itemsByRule[rule.id] ?? [])
                    .filter { !isNested($0.path) }
                    .sorted { $0.allocatedSize != $1.allocatedSize ? $0.allocatedSize > $1.allocatedSize : $0.path < $1.path }
                return items.isEmpty ? nil : RuleCleanupReport.Group(rule: rule, items: items)
            }
            .sorted { $0.totalBytes > $1.totalBytes }
    }
}

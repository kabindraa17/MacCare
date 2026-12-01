import Foundation

/// A file with the same size as at least one other file, so it might be a duplicate.
struct DuplicateCandidate: Sendable {
    let path: String
    let node: FileNode
    /// The file, or a folder it's inside, is hidden.
    let isHidden: Bool
}

/// Which files the Duplicate Finder compares.
struct DuplicateSearchCriteria: Sendable, Equatable, Hashable {
    /// Files smaller than this aren't compared. Empty files never are.
    var minimumSize: Int64 = 1_000_000
    var includeHidden = false
    /// Files in the Library folder belong to apps, which may rely on every copy.
    var includeLibrary = false

    static let sizeChoices: [Int64] = [1, 100_000, 1_000_000, 10_000_000, 100_000_000]

    /// Indexes `result` and groups its files by size, on a background thread.
    @concurrent
    func buildSizeGroups(from result: ScanResult, homeDirectory: URL) async throws -> DuplicateSizeGroups {
        try sizeGroups(in: ScanFileIndex.make(from: result), homeDirectory: homeDirectory)
    }

    /// Files from the scan that pass the filters and share their size with at least one other file,
    /// grouped by size. Packages are never compared: they're folders, not single files.
    func sizeGroups(in index: ScanFileIndex, homeDirectory: URL) throws -> DuplicateSizeGroups {
        let libraryPrefix = PathNormalizer.normalizedPath(homeDirectory) + "/Library/"
        let minimum = max(1, minimumSize)
        var bySize: [Int64: [DuplicateCandidate]] = [:]
        var considered = 0

        for (position, entry) in index.entries.enumerated() {
            if position % 50_000 == 0 { try Task.checkCancellation() }
            let node = entry.node
            guard node.kind == .file, node.logicalSize >= minimum else { continue }
            if !includeHidden && entry.isHidden { continue }
            let path = index.path(of: entry)
            if !includeLibrary && path.hasPrefix(libraryPrefix) { continue }
            considered += 1
            bySize[node.logicalSize, default: []].append(DuplicateCandidate(path: path, node: node, isHidden: entry.isHidden))
        }

        let groups = bySize.values
            .filter { $0.count > 1 }
            .map { $0.sorted { $0.path < $1.path } }
            .sorted { $0[0].node.logicalSize > $1[0].node.logicalSize }
        return DuplicateSizeGroups(groups: groups, consideredCount: considered)
    }
}

/// Files that share a size, the first step in finding duplicates.
struct DuplicateSizeGroups: Sendable {
    let groups: [[DuplicateCandidate]]
    /// Files that passed the filters, before grouping by size.
    let consideredCount: Int

    var candidateCount: Int { groups.reduce(0) { $0 + $1.count } }
    var candidateBytes: Int64 { groups.reduce(0) { $0 + $1.reduce(0) { $0 + $1.node.logicalSize } } }
}

struct DuplicateSearchProgress: Sendable, Equatable {
    enum Stage: Sendable, Equatable {
        /// Reading the start and end of each file to rule out most non-duplicates quickly.
        case sampling
        /// Reading whole files to compute their SHA-256 digests.
        case hashing
    }

    var stage: Stage
    var filesDone: Int
    var fileTotal: Int
    var bytesDone: Int64
    var byteTotal: Int64
    var currentName: String

    /// Sampling progress counts files. Hashing progress counts bytes, since file sizes vary widely.
    var fraction: Double {
        switch stage {
        case .sampling: fileTotal > 0 ? Double(filesDone) / Double(fileTotal) : 0
        case .hashing: byteTotal > 0 ? Double(bytesDone) / Double(byteTotal) : 0
        }
    }
}

/// One copy in a group of identical files.
struct DuplicateFile: Identifiable, Sendable {
    let path: String
    let node: FileNode
    /// The file system's identifier, read while comparing. Used to check the file hasn't been replaced.
    let fileIdentifier: UInt64?
    /// macOS reports the file may share storage with another file (an APFS clone), so moving it to
    /// the Trash may free less space than its size.
    let mayShareStorage: Bool
    let isHidden: Bool

    var id: String { path }
    var name: String { node.name }
    var allocatedSize: Int64 { node.allocatedSize }
    var modificationDate: Date? { node.modificationDate }
    var url: URL { URL(filePath: path, directoryHint: .notDirectory) }
    var folderPath: String { (path as NSString).deletingLastPathComponent }

    var identity: FileIdentity {
        FileIdentity(
            path: path, kind: .file, fileIdentifier: fileIdentifier,
            logicalSize: node.logicalSize, modificationDate: node.modificationDate
        )
    }

    var selectedItem: SelectedItem {
        SelectedItem(
            identity: identity, name: node.name, category: node.category,
            allocatedSize: node.allocatedSize, isSizeKnown: true, isHidden: isHidden
        )
    }
}

/// Files with identical contents: the same size and the same SHA-256 digest.
struct DuplicateGroup: Identifiable, Sendable {
    /// The size and SHA-256 digest, which identify the contents.
    let id: String
    let logicalSize: Int64
    /// At least two copies, sorted by path.
    let files: [DuplicateFile]

    var digest: String { String(id.split(separator: ":").last ?? "") }
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.allocatedSize } }
    /// Space freed by keeping one copy and moving the others to the Trash.
    var reclaimableBytes: Int64 { totalBytes - (files.map(\.allocatedSize).max() ?? 0) }
    var name: String { files.first?.name ?? "" }
    var category: FileCategory { files.first?.node.category ?? .other }

    /// The group without files at or inside `paths`, or nil when fewer than two are left.
    func removing(_ paths: Set<String>) -> DuplicateGroup? {
        let remaining = files.filter { !PathNormalizer.isAtOrInside($0.path, anyOf: paths) }
        guard remaining.count > 1 else { return nil }
        return DuplicateGroup(id: id, logicalSize: logicalSize, files: remaining)
    }
}

/// What a duplicate search found.
struct DuplicateSearchOutcome: Sendable {
    let groups: [DuplicateGroup]
    /// Files compared, after removing extra hard links to the same file.
    let comparedCount: Int
    /// Files that couldn't be read. They're left out.
    let unreadableCount: Int
    /// Files that changed since the scan or while being read. They're left out.
    let changedCount: Int
    let bytesRead: Int64
}

/// A completed duplicate search for one scan result.
struct DuplicateReport: Sendable {
    let resultID: UUID
    let criteria: DuplicateSearchCriteria
    let generatedAt: Date
    /// Largest reclaimable space first.
    let groups: [DuplicateGroup]
    /// Files that passed the filters.
    let consideredCount: Int
    let comparedCount: Int
    let unreadableCount: Int
    let changedCount: Int
    let bytesRead: Int64

    init(resultID: UUID, criteria: DuplicateSearchCriteria, generatedAt: Date, sizeGroups: DuplicateSizeGroups, outcome: DuplicateSearchOutcome) {
        self.init(
            resultID: resultID, criteria: criteria, generatedAt: generatedAt,
            groups: outcome.groups.sorted(by: Self.largestFirst),
            consideredCount: sizeGroups.consideredCount, comparedCount: outcome.comparedCount,
            unreadableCount: outcome.unreadableCount, changedCount: outcome.changedCount, bytesRead: outcome.bytesRead
        )
    }

    private init(
        resultID: UUID, criteria: DuplicateSearchCriteria, generatedAt: Date, groups: [DuplicateGroup],
        consideredCount: Int, comparedCount: Int, unreadableCount: Int, changedCount: Int, bytesRead: Int64
    ) {
        self.resultID = resultID
        self.criteria = criteria
        self.generatedAt = generatedAt
        self.groups = groups
        self.consideredCount = consideredCount
        self.comparedCount = comparedCount
        self.unreadableCount = unreadableCount
        self.changedCount = changedCount
        self.bytesRead = bytesRead
    }

    /// Copies beyond the first in each group.
    var extraCopyCount: Int { groups.reduce(0) { $0 + $1.files.count - 1 } }
    var reclaimableBytes: Int64 { groups.reduce(0) { $0 + $1.reclaimableBytes } }

    /// The report without the given files. Groups left with one copy are no longer duplicates.
    func removing(paths: some Sequence<String>) -> DuplicateReport {
        let removed = Set(paths)
        guard !removed.isEmpty else { return self }
        return DuplicateReport(
            resultID: resultID, criteria: criteria, generatedAt: generatedAt,
            groups: groups.compactMap { $0.removing(removed) },
            consideredCount: consideredCount, comparedCount: comparedCount,
            unreadableCount: unreadableCount, changedCount: changedCount, bytesRead: bytesRead
        )
    }

    static func largestFirst(_ lhs: DuplicateGroup, _ rhs: DuplicateGroup) -> Bool {
        if lhs.reclaimableBytes != rhs.reclaimableBytes { return lhs.reclaimableBytes > rhs.reclaimableBytes }
        return lhs.id < rhs.id
    }
}

/// How to choose the one copy to keep in each group when selecting duplicates automatically.
enum DuplicateKeepRule: String, CaseIterable, Identifiable, Sendable {
    case newest
    case oldest
    case shortestPath

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newest: "Keep the Newest Copy"
        case .oldest: "Keep the Oldest Copy"
        case .shortestPath: "Keep the Copy Nearest the Top Folder"
        }
    }

    /// The copy to keep. Ties are broken by path, so the choice is always the same.
    func keeper(in files: [DuplicateFile]) -> DuplicateFile? {
        files.min { lhs, rhs in
            switch self {
            case .newest:
                if lhs.node.sortDate != rhs.node.sortDate { return lhs.node.sortDate > rhs.node.sortDate }
            case .oldest:
                // Files without a date sort last here: their age isn't known.
                let left = lhs.modificationDate ?? .distantFuture, right = rhs.modificationDate ?? .distantFuture
                if left != right { return left < right }
            case .shortestPath:
                break
            }
            let leftDepth = lhs.path.split(separator: "/").count, rightDepth = rhs.path.split(separator: "/").count
            if leftDepth != rightDepth { return leftDepth < rightDepth }
            if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
            return lhs.path < rhs.path
        }
    }
}

/// Selection rules for duplicates. Every rule leaves at least one copy in each group unselected.
enum DuplicateSelection {
    /// Every copy except the one `rule` keeps, in every group.
    static func extraCopies(in groups: [DuplicateGroup], keeping rule: DuplicateKeepRule) -> [DuplicateFile] {
        groups.flatMap { group -> [DuplicateFile] in
            guard let keeper = rule.keeper(in: group.files) else { return [] }
            return group.files.filter { $0.path != keeper.path }
        }
    }

    /// In groups with at least one copy inside `folder`, every copy outside it. Groups with no copy
    /// inside the folder are left alone.
    static func copies(outside folder: String, in groups: [DuplicateGroup]) -> [DuplicateFile] {
        groups.flatMap { group -> [DuplicateFile] in
            let inside = group.files.filter { isInside($0.path, folder) }
            guard !inside.isEmpty else { return [] }
            return group.files.filter { !isInside($0.path, folder) }
        }
    }

    /// In groups with at least one copy outside `folder`, every copy inside it.
    static func copies(inside folder: String, in groups: [DuplicateGroup]) -> [DuplicateFile] {
        groups.flatMap { group -> [DuplicateFile] in
            let outside = group.files.filter { !isInside($0.path, folder) }
            guard !outside.isEmpty else { return [] }
            return group.files.filter { isInside($0.path, folder) }
        }
    }

    private static func isInside(_ path: String, _ folder: String) -> Bool {
        PathNormalizer.isDescendant(path, of: folder)
    }

    /// Advice for moving `items` to the Trash: for each, the copies that must still exist.
    ///
    /// When every copy in a group is among `items`, the copy `fallbackRule` picks is kept and the
    /// others depend on it. Items that are no longer part of any group are always kept, because
    /// they may now be the only copy.
    static func advice(
        for items: [SelectedItem],
        groups: [DuplicateGroup],
        fallbackRule: DuplicateKeepRule = .newest
    ) -> CleanupAdvice {
        var groupByPath: [String: Int] = [:]
        for (index, group) in groups.enumerated() {
            for file in group.files { groupByPath[file.path] = index }
        }

        var required: [String: [FileIdentity]] = [:]
        var selectedByGroup: [Int: Set<String>] = [:]
        for item in items {
            if let index = groupByPath[item.path] {
                selectedByGroup[index, default: []].insert(item.path)
            } else {
                required[item.path] = []
            }
        }

        var sharedStorage = 0
        for (index, selected) in selectedByGroup {
            let group = groups[index]
            var remaining = group.files.filter { !selected.contains($0.path) }
            if remaining.isEmpty, let keeper = fallbackRule.keeper(in: group.files) {
                required[keeper.path] = []
                remaining = [keeper]
            }
            let keepers = remaining.map(\.identity)
            for file in group.files where selected.contains(file.path) && required[file.path] == nil {
                required[file.path] = keepers
                if file.mayShareStorage { sharedStorage += 1 }
            }
        }

        var notes = ["Before moving each file, MacCare checks that another copy still exists and hasn't changed. If it can't confirm one, it keeps the file."]
        if sharedStorage > 0 {
            notes.append("\(sharedStorage) file\(sharedStorage == 1 ? " may share its" : "s may share their") storage with other files (APFS clones), so less space may be freed than shown.")
        }
        return CleanupAdvice(notes: notes, requiredCopies: required)
    }
}

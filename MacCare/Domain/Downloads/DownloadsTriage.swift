import Foundation

/// A kind of download that can probably go, and why.
enum DownloadFinding: String, CaseIterable, Identifiable, Sendable {
    /// Disk images, installer packages and app archives.
    case installer
    /// Archives whose contents are already unpacked next to them.
    case unpackedArchive
    /// Files with the same content as another download.
    case duplicate
    /// Downloads that stopped before they finished.
    case unfinished
    /// Downloads not added or opened in a while.
    case old

    var id: String { rawValue }

    var title: String {
        switch self {
        case .installer: "Installers"
        case .unpackedArchive: "Archives Already Unpacked"
        case .duplicate: "Downloaded More Than Once"
        case .unfinished: "Unfinished Downloads"
        case .old: "Not Opened in a While"
        }
    }

    var explanation: String {
        switch self {
        case .installer:
            "Disk images, installer packages and app archives. Once an app is installed you usually don't need its installer, but you'd need to download it again to reinstall. MacCare checks each one against the apps in your Applications folders."
        case .unpackedArchive:
            "Archives whose contents are already next to them in Downloads, so the archive is a second copy. Check the unpacked folder has everything before removing the archive."
        case .duplicate:
            "Files with exactly the same content as another download, usually from downloading the same thing twice. The other copy stays: MacCare only moves a copy if the one it keeps is still there, unchanged."
        case .unfinished:
            "Files left behind when a download stopped before it finished. Browsers can't open them, and resuming usually means starting again. Ones changed in the last day may still be downloading."
        case .old:
            "Downloads you haven't opened in a while, largest first. MacCare can't know whether you still need them, so check each one."
        }
    }

    var systemImage: String {
        switch self {
        case .installer: "shippingbox"
        case .unpackedArchive: "doc.zipper"
        case .duplicate: "square.on.square"
        case .unfinished: "arrow.down.circle.dotted"
        case .old: "clock"
        }
    }
}

/// How long a download must have gone unopened to be listed as not opened in a while.
enum DownloadAge: Int, CaseIterable, Identifiable, Sendable {
    case threeMonths = 90
    case sixMonths = 180
    case oneYear = 365
    case twoYears = 730

    var id: Int { rawValue }
    var days: Int { rawValue }

    var title: String {
        switch self {
        case .threeMonths: "3 Months"
        case .sixMonths: "6 Months"
        case .oneYear: "1 Year"
        case .twoYears: "2 Years"
        }
    }
}

/// When a download was added to its folder and last opened, as far as macOS recorded.
struct DownloadUsage: Sendable, Equatable {
    var dateAdded: Date?
    var lastOpened: Date?
}

/// Reads when downloads were added and opened. Reads metadata only, never file contents.
protocol DownloadUsageReading: Sendable {
    func usage(of url: URL) -> DownloadUsage
}

/// A download MacCare thinks can probably go.
struct DownloadItem: Identifiable, Sendable {
    let node: FileNode
    let path: String
    let finding: DownloadFinding
    /// What MacCare found, such as “Slack 4.41 is installed.”
    let detail: String
    /// Something to check before removing it, shown as a warning.
    let caution: String?
    /// For a copy: the download with the same content that stays. The copy is moved only if that
    /// one still exists, unchanged.
    let keptCopy: FileIdentity?
    /// For an installer: the installed app it's for, if one matches.
    var appName: String? = nil
    let usage: DownloadUsage

    /// An installer no installed app matches.
    var isUnmatchedInstaller: Bool { finding == .installer && appName == nil }

    var id: String { path }
    var name: String { node.name }
    var allocatedSize: Int64 { node.allocatedSize }
    var url: URL { URL(filePath: path, directoryHint: node.isContainer ? .isDirectory : .notDirectory) }
    var selectedItem: SelectedItem { SelectedItem(node: node, url: url) }
}

/// What's in the Downloads folder of a scan, sorted into downloads that can probably go.
///
/// Only items directly inside Downloads are looked at: a folder there counts as one item.
/// Each item is listed under one finding at most.
struct DownloadsReport: Sendable {
    enum Coverage: Sendable, Equatable {
        /// The scan included the Downloads folder.
        case scanned
        /// The scan was of a folder that doesn't include Downloads.
        case notInScan
        /// macOS didn't let MacCare list the Downloads folder.
        case unreadable
    }

    let resultID: UUID
    let downloadsPath: String
    let coverage: Coverage
    /// Space the whole Downloads folder uses.
    let totalSize: Int64
    /// Items directly inside Downloads, not counting hidden ones.
    let itemCount: Int
    let oldAfter: DownloadAge
    /// Every listed item, grouped by finding in `DownloadFinding` order.
    let items: [DownloadItem]

    func items(_ finding: DownloadFinding) -> [DownloadItem] {
        items.filter { $0.finding == finding }
    }

    /// Space the listed items use.
    var listedSize: Int64 { items.reduce(0) { $0 + $1.allocatedSize } }

    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip"]
    static let archiveExtensions: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "7z", "rar", "zst"]

    /// Builds the report on a background thread. Reads installed apps' names from `apps`, usage
    /// dates from `usage`, and the contents of same-size files to confirm copies.
    @concurrent
    static func build(
        result: ScanResult,
        homeDirectory: URL,
        apps: [InstalledApp],
        usage: any DownloadUsageReading,
        oldAfter: DownloadAge,
        now: Date = Date(),
        hasher: FileHasher = FileHasher()
    ) async throws -> DownloadsReport {
        try make(result: result, homeDirectory: homeDirectory, apps: apps, usage: usage, oldAfter: oldAfter, now: now, hasher: hasher)
    }

    static func make(
        result: ScanResult,
        homeDirectory: URL,
        apps: [InstalledApp],
        usage: any DownloadUsageReading,
        oldAfter: DownloadAge,
        now: Date = Date(),
        hasher: FileHasher = FileHasher()
    ) throws -> DownloadsReport {
        let downloadsPath = PathNormalizer.normalizedPath(homeDirectory.appending(path: "Downloads", directoryHint: .isDirectory))
        func empty(_ coverage: Coverage, size: Int64 = 0) -> DownloadsReport {
            DownloadsReport(resultID: result.id, downloadsPath: downloadsPath, coverage: coverage, totalSize: size, itemCount: 0, oldAfter: oldAfter, items: [])
        }
        guard let folder = node(at: downloadsPath, in: result) else { return empty(.notInScan) }
        if folder.flags.contains(.unreadable) { return empty(.unreadable, size: folder.allocatedSize) }

        let entries = folder.children.filter { !$0.name.hasPrefix(".") && $0.kind != .symlink && !$0.flags.contains(.hardLinkDuplicate) }
        func path(_ node: FileNode) -> String { downloadsPath + "/" + node.name }

        var found: [String: DownloadItem] = [:]
        func add(_ node: FileNode, _ finding: DownloadFinding, _ detail: String, caution: String? = nil, keptCopy: FileIdentity? = nil, appName: String? = nil, usage: DownloadUsage = DownloadUsage()) {
            let itemPath = path(node)
            guard found[itemPath] == nil else { return }
            found[itemPath] = DownloadItem(
                node: node, path: itemPath, finding: finding, detail: detail, caution: caution,
                keptCopy: keptCopy, appName: appName, usage: usage
            )
        }

        // Unfinished downloads first: they're never anything else.
        let recentCutoff = now.addingTimeInterval(-86_400)
        for entry in entries {
            let ext = (entry.name as NSString).pathExtension.lowercased()
            guard let app = DiagnosticsReport.downloadExtensions[ext] else { continue }
            let isRecent = (entry.modificationDate ?? .distantPast) > recentCutoff
            add(entry, .unfinished, "An unfinished download from \(app).",
                caution: isRecent ? "Changed in the last day. It may still be downloading." : nil)
        }

        // Copies: same size, then the same SHA-256 digest.
        try Task.checkCancellation()
        for group in try copies(among: entries.filter { $0.kind == .file && $0.logicalSize > 0 && found[path($0)] == nil }, path: path, hasher: hasher) {
            let kept = group[0]
            let keptIdentity = SelectedItem(node: kept, url: URL(filePath: path(kept))).identity
            for copy in group.dropFirst() {
                add(copy, .duplicate, "Same content as “\(kept.name)”, which stays.", keptCopy: keptIdentity)
            }
        }

        // Installers and archives.
        let matcher = InstallerMatcher(apps: apps)
        let names = entries.map(\.name)
        for entry in entries where found[path(entry)] == nil {
            let ext = (entry.name as NSString).pathExtension.lowercased()
            let isInstaller = installerExtensions.contains(ext)
            let isArchive = archiveExtensions.contains(ext)
            guard isInstaller || isArchive else { continue }

            if isArchive, let sibling = ArchiveName.unpackedSibling(of: entry.name, among: names) {
                add(entry, .unpackedArchive, "Its contents are in “\(sibling)” next to it.")
                continue
            }
            if let match = matcher.match(entry.name) {
                add(entry, .installer, match.detail, caution: match.caution, appName: match.app.name)
            } else if isInstaller {
                add(entry, .installer, "An installer for an app that isn't in your Applications folders.",
                    caution: "No installed app matches its name. If you haven't installed it yet, you'd need to download it again.")
            }
        }

        // Everything else that hasn't been added or opened in a while.
        let cutoff = now.addingTimeInterval(-Double(oldAfter.days) * 86_400)
        for entry in entries where found[path(entry)] == nil {
            try Task.checkCancellation()
            let recorded = usage.usage(of: URL(filePath: path(entry)))
            let added = recorded.dateAdded ?? entry.modificationDate
            let latest = [added, recorded.lastOpened].compactMap { $0 }.max()
            guard let latest, latest < cutoff else { continue }
            add(entry, .old, Self.usageDescription(added: added, lastOpened: recorded.lastOpened), usage: DownloadUsage(dateAdded: added, lastOpened: recorded.lastOpened))
        }

        let order = Dictionary(uniqueKeysWithValues: DownloadFinding.allCases.enumerated().map { ($1, $0) })
        let items = found.values.sorted { lhs, rhs in
            if lhs.finding != rhs.finding { return order[lhs.finding]! < order[rhs.finding]! }
            // Installers with a matching app first, since they're the clearest to remove.
            if lhs.finding == .installer, (lhs.caution == nil) != (rhs.caution == nil) { return lhs.caution == nil }
            if lhs.isUnmatchedInstaller != rhs.isUnmatchedInstaller { return !lhs.isUnmatchedInstaller }
            if lhs.allocatedSize != rhs.allocatedSize { return lhs.allocatedSize > rhs.allocatedSize }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return DownloadsReport(
            resultID: result.id, downloadsPath: downloadsPath, coverage: .scanned,
            totalSize: folder.allocatedSize, itemCount: entries.count, oldAfter: oldAfter, items: items
        )
    }

    /// The node at `path` in the scan, if the scan includes it.
    static func node(at path: String, in result: ScanResult) -> FileNode? {
        let rootPath = PathNormalizer.normalizedPath(result.rootURL)
        if path == rootPath { return result.root }
        guard PathNormalizer.isDescendant(path, of: rootPath) else { return nil }
        var node = result.root
        for component in path.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1).split(separator: "/") {
            guard let child = node.children.first(where: { $0.name == component }), child.kind == .directory else { return nil }
            node = child
        }
        return node
    }

    /// Groups of files with identical content, each with the copy to keep first: the one whose
    /// name isn't a copy's name, then the oldest.
    static func copies(among files: [FileNode], path: (FileNode) -> String, hasher: FileHasher) throws -> [[FileNode]] {
        var groups: [[FileNode]] = []
        for sameSize in Dictionary(grouping: files, by: \.logicalSize).values where sameSize.count > 1 {
            var byDigest: [String: [FileNode]] = [:]
            for file in sameSize {
                try Task.checkCancellation()
                guard let digest = try? hasher.fullDigest(of: URL(filePath: path(file)), expectedSize: file.logicalSize, onBytes: { _ in }) else { continue }
                byDigest[digest, default: []].append(file)
            }
            for group in byDigest.values where group.count > 1 {
                groups.append(group.sorted { lhs, rhs in
                    let lhsCopy = ArchiveName.looksLikeCopy(lhs.name), rhsCopy = ArchiveName.looksLikeCopy(rhs.name)
                    if lhsCopy != rhsCopy { return !lhsCopy }
                    if lhs.sortDate != rhs.sortDate { return lhs.sortDate < rhs.sortDate }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                })
            }
        }
        return groups.sorted { $0[0].name.localizedStandardCompare($1[0].name) == .orderedAscending }
    }

    static func usageDescription(added: Date?, lastOpened: Date?) -> String {
        func ago(_ date: Date) -> String { date.formatted(.relative(presentation: .named, unitsStyle: .wide)) }
        let addedText = added.map { "Added \(ago($0))." } ?? "No record of when it was added."
        let openedText = lastOpened.map { "Last opened \(ago($0))." } ?? "No record of being opened."
        return addedText + " " + openedText
    }
}

/// Matches installer names to installed apps, such as “Slack-4.41.97-macOS.dmg” to Slack.
struct InstallerMatcher: Sendable {
    struct Match: Sendable, Equatable {
        let app: InstalledApp
        let detail: String
        let caution: String?
    }

    private let appsByKey: [String: InstalledApp]

    init(apps: [InstalledApp]) {
        var byKey: [String: InstalledApp] = [:]
        for app in apps {
            for name in [app.name] + app.alternateNames {
                let key = Self.key(name)
                if key.count >= 3, byKey[key] == nil { byKey[key] = app }
            }
        }
        appsByKey = byKey
    }

    func match(_ fileName: String) -> Match? {
        let stem = ArchiveName.stem(of: fileName)
        guard let app = appsByKey[Self.key(stem)] else { return nil }
        let installerVersion = Self.version(in: stem)
        if let installerVersion, let installed = app.version, Self.compare(installerVersion, installed) == .orderedDescending {
            return Match(
                app: app,
                detail: "\(app.name) \(installed) is installed.",
                caution: "This is version \(installerVersion), newer than the installed \(installed). It may be an update you haven't installed yet."
            )
        }
        let version = app.version.map { " \($0)" } ?? ""
        return Match(app: app, detail: "\(app.name)\(version) is installed.", caution: nil)
    }

    /// Words installer names add that aren't part of the app's name.
    static let extraWords: Set<String> = [
        "installer", "install", "setup", "full", "universal", "mac", "macos", "osx", "darwin",
        "apple", "silicon", "applesilicon", "intel", "arm", "arm64", "aarch64", "x64", "x86", "x8664", "amd64",
        "latest", "stable", "release", "final", "beta", "dmg", "pkg", "app",
    ]

    /// A name reduced to the letters and digits that identify the app: lowercase, without
    /// versions, platform words or separators. “Google Chrome” and “googlechrome-universal” both
    /// give “googlechrome”.
    static func key(_ name: String) -> String {
        var text = name.lowercased()
        for pattern in [#"x86[_-]?64"#, #"aarch64"#, #"arm64"#, #"apple[ _-]?silicon"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var kept = words.filter { word in
            !extraWords.contains(word) && !word.allSatisfy(\.isNumber) && !(word.hasPrefix("v") && word.dropFirst().allSatisfy(\.isNumber) && word.count > 1)
        }
        // Names run together, such as “zoomusInstallerFull”.
        if kept.count == 1 {
            var joined = kept[0]
            var changed = true
            while changed {
                changed = false
                for word in extraWords where word.count >= 4 && joined.hasSuffix(word) && joined.count - word.count >= 3 {
                    joined.removeLast(word.count)
                    changed = true
                }
            }
            kept = [joined]
        }
        return kept.joined()
    }

    /// The first version number in a name, such as “4.41.97” in “Slack-4.41.97-macOS”.
    static func version(in name: String) -> String? {
        var text = name
        for pattern in [#"(?i)x86[_-]?64"#, #"(?i)aarch64"#, #"(?i)arm64"#, #"(?i)amd64"#, #"(?i)x64"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        guard let range = text.range(of: #"(?<![A-Za-z0-9])[vV]?\d+(\.\d+)+"#, options: .regularExpression) else { return nil }
        return String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
    }

    /// Compares dotted version numbers part by part, so “4.10” is newer than “4.9”.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ version: String) -> [Int] {
            version.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(lhs), b = parts(rhs)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

/// Names of archives and the items unpacking them creates.
enum ArchiveName {
    /// Extensions that come in pairs, such as “.tar.gz”.
    private static let compound = [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"]

    /// The name without its extension, or both parts of a compound one.
    static func stem(of name: String) -> String {
        let lower = name.lowercased()
        if let suffix = compound.first(where: { lower.hasSuffix($0) }) {
            return String(name.dropLast(suffix.count))
        }
        return (name as NSString).deletingPathExtension
    }

    /// The item next to an archive that holds its unpacked contents, if there is one: a folder,
    /// app or file named like the archive, or like it with a number added, as Archive Utility
    /// does when the name is taken. A version number may be left out, as in “Tool-2.1.zip” → “Tool.app”.
    static func unpackedSibling(of archive: String, among names: [String]) -> String? {
        let stem = stem(of: archive)
        let key = InstallerMatcher.key(stem)
        for name in names where name != archive {
            let ext = (name as NSString).pathExtension.lowercased()
            guard !DownloadsReport.archiveExtensions.contains(ext), !DownloadsReport.installerExtensions.contains(ext) else { continue }
            let siblingStem = ext == "app" ? (name as NSString).deletingPathExtension : name
            if siblingStem == stem || withoutCopyNumber(siblingStem) == stem {
                return name
            }
            if ext == "app", key.count >= 3, InstallerMatcher.key(siblingStem) == key {
                return name
            }
        }
        return nil
    }

    /// “Report (1).pdf” and “Report 2.pdf” look like copies of “Report.pdf”.
    static func looksLikeCopy(_ name: String) -> Bool {
        let stem = (name as NSString).deletingPathExtension
        return withoutCopyNumber(stem) != stem || stem.lowercased().hasSuffix(" copy")
    }

    /// The name without a copy number such as “ (1)”, “ 2” or “-1”.
    static func withoutCopyNumber(_ name: String) -> String {
        for pattern in [#" \(\d+\)$"#, #" \d+$"#, #"-\d$"#] {
            if let range = name.range(of: pattern, options: .regularExpression) {
                return String(name[..<range.lowerBound])
            }
        }
        return name
    }
}

import Darwin
import Foundation

/// How urgent a diagnostic finding is.
enum HealthLevel: Int, Comparable, Codable, Sendable {
    case good
    case notice
    case warning
    case critical

    static func < (lhs: HealthLevel, rhs: HealthLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Whether the startup disk has enough free space for macOS to work well.
struct StorageHealth: Equatable, Sendable {
    let level: HealthLevel
    let title: String
    let message: String
    /// Space macOS can provide for important work, including purgeable space it frees on demand.
    let usableBytes: Int64
    let usableFraction: Double

    private static let gigabyte: Int64 = 1_000_000_000

    static func evaluate(_ info: VolumeInfo) -> StorageHealth {
        let usable = max(info.availableCapacity, info.availableForImportantUsage ?? 0)
        let fraction = info.totalCapacity > 0 ? Double(usable) / Double(info.totalCapacity) : 0
        let available = "\(usable.formattedBytes) is available (\(fraction.formatted(.percent.precision(.fractionLength(0)))) of the disk)."

        var purgeableNote = ""
        if let purgeable = info.estimatedPurgeable, purgeable >= gigabyte {
            purgeableNote = " That includes about \(purgeable.formattedBytes) of purgeable space macOS frees automatically when needed."
        }

        if usable < 5 * gigabyte || fraction < 0.05 {
            return StorageHealth(
                level: .critical,
                title: "Your Startup Disk Is Almost Full",
                message: "\(available)\(purgeableNote) macOS needs free space for updates, memory and temporary files, so apps may slow down or stop working. Free up space soon.",
                usableBytes: usable, usableFraction: fraction
            )
        }
        if usable < 15 * gigabyte || fraction < 0.10 {
            return StorageHealth(
                level: .warning,
                title: "Storage Is Running Low",
                message: "\(available)\(purgeableNote) Keeping at least 15 GB or 10% free helps macOS install updates and run smoothly.",
                usableBytes: usable, usableFraction: fraction
            )
        }
        if fraction < 0.20 {
            return StorageHealth(
                level: .notice,
                title: "Storage Is Getting Full",
                message: "\(available)\(purgeableNote) There's enough for now.",
                usableBytes: usable, usableFraction: fraction
            )
        }
        return StorageHealth(
            level: .good,
            title: "Plenty of Free Space",
            message: "\(available)\(purgeableNote)",
            usableBytes: usable, usableFraction: fraction
        )
    }
}

/// What a symbolic link points to, checked on disk.
enum LinkStatus: Sendable, Equatable {
    case valid
    /// The destination doesn't exist.
    case broken(destination: String?)
    /// The link leads back to itself.
    case loop(destination: String?)
    /// MacCare isn't allowed to look at the destination, so it can't tell.
    case unchecked
}

/// Checks symbolic links on disk. Replaced in tests.
struct LinkChecker: Sendable {
    let check: @Sendable (String) -> LinkStatus

    static let fileSystem = LinkChecker { path in
        let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
        var info = stat()
        // `stat` follows the link, and any further links, to the final destination.
        if stat(path, &info) == 0 { return .valid }
        switch errno {
        case ENOENT, ENOTDIR: return .broken(destination: destination)
        case ELOOP: return .loop(destination: destination)
        default: return .unchecked
        }
    }
}

/// Problems found in the latest scan: broken links, unfinished downloads and unreadable items,
/// along with how much the Trash holds.
///
/// Links are checked on disk; everything else comes from the scan tree. Package contents, the
/// Trash, and app containers are never listed.
struct DiagnosticsReport: Sendable {
    struct Item: Identifiable, Sendable {
        let node: FileNode
        let path: String
        /// The item, or a folder it's inside, is hidden.
        let isHidden: Bool
        let detail: String
        /// Modified in the last day. An unfinished download may still be in progress.
        let isRecent: Bool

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

    /// How much the Trash holds, if the scan included it.
    struct TrashUsage: Sendable, Equatable {
        let bytes: Int64
        let itemCount: Int
        /// False when macOS didn't let MacCare look inside.
        let isReadable: Bool
    }

    /// Extensions browsers and download tools give unfinished downloads, with who uses them.
    static let downloadExtensions: [String: String] = [
        "download": "Safari",
        "crdownload": "Chrome, Edge, Brave or another Chromium-based browser",
        "part": "Firefox",
        "partial": "Microsoft Edge",
        "opdownload": "Opera",
        "!ut": "µTorrent",
        "!qb": "qBittorrent",
    ]

    static let maxListedItems = 5_000

    let resultID: UUID
    let generatedAt: Date
    /// Broken links, sorted by path. At most `maxListedItems`.
    let brokenLinks: [Item]
    let brokenLinkCount: Int
    let checkedLinkCount: Int
    /// Links whose destination MacCare wasn't allowed to check.
    let uncheckedLinkCount: Int
    /// Largest first. At most `maxListedItems`.
    let incompleteDownloads: [Item]
    let incompleteDownloadCount: Int
    /// Items the scan couldn't read, as recorded by the scan.
    let unreadable: [ScanIssue]
    /// Every unreadable item, including those not recorded in detail.
    let unreadableCount: Int
    let trash: TrashUsage?
    let homePath: String

    var items: [Item] { brokenLinks + incompleteDownloads }

    /// A folder for display, with the home folder shown as “~”.
    func displayPath(_ path: String) -> String {
        if path == homePath { return "~" }
        return PathNormalizer.isDescendant(path, of: homePath) ? "~" + path.dropFirst(homePath.count) : path
    }

    /// Builds the report on a background thread. Checks for cancellation as it goes.
    @concurrent
    static func build(
        result: ScanResult,
        homeDirectory: URL,
        now: Date = Date(),
        linkChecker: LinkChecker = .fileSystem
    ) async throws -> DiagnosticsReport {
        try make(result: result, homeDirectory: homeDirectory, now: now, linkChecker: linkChecker)
    }

    static func make(
        result: ScanResult,
        homeDirectory: URL,
        now: Date = Date(),
        linkChecker: LinkChecker = .fileSystem
    ) throws -> DiagnosticsReport {
        let homePath = PathNormalizer.normalizedPath(homeDirectory)
        let library = homePath + "/Library"
        let trashPath = homePath + "/.Trash"
        let skippedForLinks: Set<String> = [library + "/Containers", library + "/Group Containers", trashPath]
        let recentCutoff = now.addingTimeInterval(-86_400)

        var links: [Item] = []
        var brokenCount = 0
        var checked = 0
        var unchecked = 0
        var downloads: [Item] = []
        var downloadCount = 0
        var trash: TrashUsage?

        let rootPath = result.rootURL.path
        var stack: [(node: FileNode, path: String, isHidden: Bool)] = [(result.root, rootPath, false)]
        var visited = 0

        while let (node, path, isHidden) = stack.popLast() {
            visited += 1
            if visited % 4_096 == 0 { try Task.checkCancellation() }

            for child in node.children {
                let childPath = path == "/" ? "/" + child.name : path + "/" + child.name
                let childHidden = isHidden || child.flags.contains(.hidden) || child.name.hasPrefix(".")

                if childPath == trashPath {
                    trash = TrashUsage(
                        bytes: child.allocatedSize,
                        itemCount: child.children.count,
                        isReadable: !child.flags.contains(.unreadable)
                    )
                    continue
                }

                switch child.kind {
                case .symlink:
                    switch linkChecker.check(childPath) {
                    case .valid:
                        checked += 1
                    case .unchecked:
                        unchecked += 1
                    case .broken(let destination), .loop(let destination):
                        checked += 1
                        brokenCount += 1
                        if links.count < maxListedItems {
                            let detail = destination.map { "Points to “\($0)”, which doesn't exist." }
                                ?? "Its destination doesn't exist."
                            links.append(Item(node: child, path: childPath, isHidden: childHidden, detail: detail, isRecent: false))
                        }
                    }
                case .file, .directory, .package:
                    let ext = (child.name as NSString).pathExtension.lowercased()
                    if let app = downloadExtensions[ext], !childHidden, !PathNormalizer.isDescendant(childPath, of: library) {
                        downloadCount += 1
                        if downloads.count < maxListedItems {
                            let isRecent = (child.modificationDate ?? .distantPast) > recentCutoff
                            downloads.append(Item(
                                node: child, path: childPath, isHidden: childHidden,
                                detail: "An unfinished download from \(app).", isRecent: isRecent
                            ))
                        }
                        continue
                    }
                    if child.kind == .directory, !skippedForLinks.contains(childPath) {
                        stack.append((child, childPath, childHidden))
                    }
                }
            }
        }

        let unreadable = result.issues.filter { $0.kind != .vanished }
        let vanished = result.issues.count - unreadable.count
        return DiagnosticsReport(
            resultID: result.id,
            generatedAt: now,
            brokenLinks: links.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
            brokenLinkCount: brokenCount,
            checkedLinkCount: checked,
            uncheckedLinkCount: unchecked,
            incompleteDownloads: downloads.sorted { $0.allocatedSize != $1.allocatedSize ? $0.allocatedSize > $1.allocatedSize : $0.path < $1.path },
            incompleteDownloadCount: downloadCount,
            unreadable: unreadable,
            unreadableCount: max(0, result.totalIssueCount - vanished),
            trash: trash,
            homePath: homePath
        )
    }
}

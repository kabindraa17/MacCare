import Foundation

/// Folder sizes from one scan, saved so the next scan of the same folder can say what changed.
///
/// Only folders of at least `minimumSize` are kept, down to `maxDepth` levels below the scanned
/// folder, so a snapshot of a whole Home folder stays small. A folder missing from a snapshot was
/// smaller than that, or didn't exist. Packages, such as apps and photo libraries, are kept as
/// single items, as everywhere else in MacCare.
struct FolderSnapshot: Codable, Sendable, Equatable, Identifiable {
    static let defaultMinimumSize: Int64 = 10_000_000
    static let defaultMaxDepth = 4

    /// The scan result's identifier.
    let id: UUID
    let locationID: UUID?
    let rootName: String
    let scannedAt: Date
    let totalSize: Int64
    /// Scan settings that change what's counted. Comparing scans made with different settings
    /// shows changes that come from the settings, not the disk.
    let includesHiddenFiles: Bool
    let excludedPaths: [String]
    let minimumSize: Int64
    /// Allocated size of each kept folder, by path relative to the scanned folder ("Library/Caches").
    let folders: [String: Int64]

    init(
        result: ScanResult,
        locationID: UUID?,
        minimumSize: Int64 = Self.defaultMinimumSize,
        maxDepth: Int = Self.defaultMaxDepth
    ) {
        id = result.id
        self.locationID = locationID
        rootName = result.root.name
        scannedAt = result.startedAt
        totalSize = result.root.allocatedSize
        includesHiddenFiles = result.options.includeHiddenFiles
        excludedPaths = result.options.excludedPaths.sorted()
        self.minimumSize = minimumSize

        var folders: [String: Int64] = [:]
        func visit(_ node: FileNode, path: String, depth: Int) {
            for child in node.children where child.isContainer && child.allocatedSize >= minimumSize {
                let childPath = path.isEmpty ? child.name : path + "/" + child.name
                folders[childPath] = child.allocatedSize
                if child.kind == .directory, depth < maxDepth {
                    visit(child, path: childPath, depth: depth + 1)
                }
            }
        }
        visit(result.root, path: "", depth: 1)
        self.folders = folders
    }
}

/// What changed between two scans of the same folder.
///
/// Folders that grew or shrank by at least `threshold` are listed, biggest change first. When one
/// subfolder accounts for most of a folder's change, that subfolder is listed instead, so the list
/// points at where the space went ("Library/Developer/Xcode") rather than at a broad parent.
struct ScanComparison: Equatable, Sendable {
    static let defaultThreshold: Int64 = 100_000_000
    /// A subfolder accounting for at least this share of its parent's change is listed instead.
    static let drillDownShare = 0.75
    /// Subfolders with at least this share of a listed folder's change are named as where it happened.
    static let partShare = 0.2

    struct Change: Identifiable, Equatable, Sendable {
        /// Path relative to the scanned folder.
        let path: String
        /// Size in the earlier scan. `nil` when it was under the snapshot's minimum size, or didn't exist.
        let before: Int64?
        /// Size in the later scan. `nil` when it's now under the minimum size, or gone.
        let after: Int64?
        let delta: Int64
        /// Subfolders where most of the change happened, biggest first, by name.
        let mainParts: [String]

        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
        /// The folders above this one, such as "Library/Developer" for "Library/Developer/Xcode".
        var parentPath: String? {
            let parent = (path as NSString).deletingLastPathComponent
            return parent.isEmpty ? nil : parent
        }
        var grew: Bool { delta > 0 }
    }

    /// The later scan's result identifier, which is also its summary's.
    let scanID: UUID
    let rootName: String
    /// When the earlier scan was made.
    let since: Date
    let totalBefore: Int64
    let totalAfter: Int64
    /// Biggest change first, whether it grew or shrank.
    let changes: [Change]
    /// Both scans counted the same things. When false, some changes may come from changed settings.
    let isLikeForLike: Bool
    let threshold: Int64

    var totalDelta: Int64 { totalAfter - totalBefore }
    var grew: [Change] { changes.filter(\.grew) }
    var shrank: [Change] { changes.filter { !$0.grew } }

    init(previous: FolderSnapshot, current: FolderSnapshot, threshold: Int64 = Self.defaultThreshold) {
        scanID = current.id
        rootName = current.rootName
        since = previous.scannedAt
        totalBefore = previous.totalSize
        totalAfter = current.totalSize
        isLikeForLike = previous.includesHiddenFiles == current.includesHiddenFiles
            && previous.excludedPaths == current.excludedPaths
        self.threshold = threshold

        // Every folder in either snapshot, by its parent, so children are easy to find.
        let paths = Set(previous.folders.keys).union(current.folders.keys)
        var childrenByParent: [String: [String]] = [:]
        for path in paths {
            childrenByParent[(path as NSString).deletingLastPathComponent, default: []].append(path)
        }
        func delta(_ path: String) -> Int64 {
            (current.folders[path] ?? 0) - (previous.folders[path] ?? 0)
        }
        func sameSignChildren(of path: String, as total: Int64) -> [(path: String, delta: Int64)] {
            (childrenByParent[path] ?? [])
                .map { ($0, delta($0)) }
                .filter { $0.1 != 0 && ($0.1 > 0) == (total > 0) }
                .sorted { Self.isListedBefore($0, $1) }
        }

        var changes: [Change] = []
        for top in childrenByParent[""] ?? [] {
            var path = top
            var change = delta(path)
            guard abs(change) >= threshold else { continue }
            // Follow a subfolder down while it accounts for most of the change.
            while let biggest = sameSignChildren(of: path, as: change).first,
                  Double(abs(biggest.delta)) >= Double(abs(change)) * Self.drillDownShare {
                path = biggest.path
                change = biggest.delta
            }
            let parts = sameSignChildren(of: path, as: change)
                .filter { Double(abs($0.delta)) >= Double(abs(change)) * Self.partShare }
                .prefix(3)
                .map { ($0.path as NSString).lastPathComponent }
            changes.append(Change(
                path: path, before: previous.folders[path], after: current.folders[path],
                delta: change, mainParts: Array(parts)
            ))
        }
        self.changes = changes.sorted { Self.isListedBefore(($0.path, $0.delta), ($1.path, $1.delta)) }
    }

    /// Biggest change first, then by path, so equal changes are always listed in the same order.
    private static func isListedBefore(_ a: (path: String, delta: Int64), _ b: (path: String, delta: Int64)) -> Bool {
        abs(a.delta) != abs(b.delta) ? abs(a.delta) > abs(b.delta) : a.path < b.path
    }

    /// One sentence about the biggest growth, for notifications. `nil` when nothing grew enough.
    func growthSentence() -> String? {
        guard isLikeForLike, let biggest = grew.first else { return nil }
        let when = since.formatted(.relative(presentation: .named))
        return "Since the scan \(when), \(biggest.path) grew \(biggest.delta.formattedBytes)."
    }
}

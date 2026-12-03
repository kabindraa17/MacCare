import Foundation

/// Folder sizes from one scan, saved so the next scan of the same folder can say what changed.
///
/// Only folders of at least `minimumSize` are kept, down to `maxDepth` levels below the scanned
/// folder, so a snapshot of a whole Home folder stays small. A folder missing from a snapshot was
/// smaller than that, or didn't exist. Packages, such as apps and photo libraries, are kept as
/// single items, as everywhere else in MacCare.
///
/// Snapshots are decoded leniently, so adding a field never invalidates a saved file.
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
    /// shows changes that come from the settings, not the disk. Only exclusions inside the
    /// scanned folder are kept, since others can't affect it.
    let includesHiddenFiles: Bool
    let excludedPaths: [String]
    /// How the snapshot was taken. Snapshots taken differently aren't compared as like for like.
    let minimumSize: Int64
    let maxDepth: Int
    /// Folders MacCare couldn't read in this scan, relative to the scanned folder. Their size was
    /// counted as zero, so a folder readable in one scan and not the other looks like it changed.
    let unreadablePaths: [String]
    /// Every unreadable folder is in `unreadablePaths`. The scanner keeps details of a limited
    /// number of problems, so with many the list is incomplete.
    let isUnreadableListComplete: Bool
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
        let rootPath = result.rootURL.path
        excludedPaths = result.options.excludedPaths
            .filter { $0 == rootPath || PathNormalizer.isDescendant($0, of: rootPath) }
            .map { Self.relative($0, to: rootPath) }
            .sorted()
        self.minimumSize = minimumSize
        self.maxDepth = maxDepth
        unreadablePaths = Array(Set(result.issues
            .filter { $0.kind == .permissionDenied || $0.kind == .other }
            .filter { PathNormalizer.isDescendant($0.path, of: rootPath) }
            .map { Self.relative($0.path, to: rootPath) }
        )).sorted()
        isUnreadableListComplete = result.issues.count >= result.totalIssueCount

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

    private static func relative(_ path: String, to root: String) -> String {
        if path == root { return "" }
        return String(root == "/" ? path.dropFirst() : path.dropFirst(root.count + 1))
    }

    private enum CodingKeys: String, CodingKey {
        case id, locationID, rootName, scannedAt, totalSize, includesHiddenFiles, excludedPaths
        case minimumSize, maxDepth, unreadablePaths, isUnreadableListComplete, folders
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        locationID = try container.decodeIfPresent(UUID.self, forKey: .locationID)
        rootName = try container.decode(String.self, forKey: .rootName)
        scannedAt = try container.decode(Date.self, forKey: .scannedAt)
        totalSize = try container.decode(Int64.self, forKey: .totalSize)
        folders = try container.decode([String: Int64].self, forKey: .folders)
        includesHiddenFiles = (try? container.decodeIfPresent(Bool.self, forKey: .includesHiddenFiles)) ?? true
        excludedPaths = (try? container.decodeIfPresent([String].self, forKey: .excludedPaths)) ?? []
        minimumSize = (try? container.decodeIfPresent(Int64.self, forKey: .minimumSize)) ?? Self.defaultMinimumSize
        maxDepth = (try? container.decodeIfPresent(Int.self, forKey: .maxDepth)) ?? Self.defaultMaxDepth
        unreadablePaths = (try? container.decodeIfPresent([String].self, forKey: .unreadablePaths)) ?? []
        // An older snapshot didn't record what it couldn't read, so it can't vouch for it.
        isUnreadableListComplete = (try? container.decodeIfPresent(Bool.self, forKey: .isUnreadableListComplete)) ?? false
    }
}

/// What changed between two scans of the same folder.
///
/// Folders that grew or shrank by at least `threshold` are listed, biggest change first. When one
/// subfolder accounts for most of a folder's change, that subfolder is listed instead, so the list
/// points at where the space went rather than at a broad parent. Folders whose own change is
/// small are still looked into, so growth in one subfolder and an equal shrink in another are
/// both listed instead of cancelling out.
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
        /// MacCare could read part of this folder in one scan but not the other, so some or all of
        /// the change may come from that rather than from the disk.
        var readabilityChanged = false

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
    /// Both scans counted the same things the same way. When false, some changes may come from
    /// changed settings.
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
            && previous.minimumSize == current.minimumSize
            && previous.maxDepth == current.maxDepth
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

        // Folders readable in only one of the scans. When either scan couldn't list them all,
        // any folder may be affected, but only folders inside a known one are flagged.
        let unreadableChanged = Set(previous.unreadablePaths).symmetricDifference(current.unreadablePaths)
        func readabilityChanged(_ path: String) -> Bool {
            unreadableChanged.contains { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }
        }

        var changes: [Change] = []
        func report(_ start: String, _ startDelta: Int64) {
            var path = start
            var change = startDelta
            // Follow a subfolder down while it accounts for most of the change, and is itself big
            // enough to list.
            while let biggest = sameSignChildren(of: path, as: change).first,
                  abs(biggest.delta) >= threshold,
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
                delta: change, mainParts: Array(parts), readabilityChanged: readabilityChanged(path)
            ))
        }
        func look(into parent: String) {
            for child in childrenByParent[parent] ?? [] {
                let change = delta(child)
                if abs(change) >= threshold {
                    report(child, change)
                } else {
                    // A small net change can hide growth and shrinking that cancel out inside.
                    look(into: child)
                }
            }
        }
        look(into: "")
        self.changes = changes.sorted { Self.isListedBefore(($0.path, $0.delta), ($1.path, $1.delta)) }
    }

    /// Biggest change first, then by path, so equal changes are always listed in the same order.
    private static func isListedBefore(_ a: (path: String, delta: Int64), _ b: (path: String, delta: Int64)) -> Bool {
        abs(a.delta) != abs(b.delta) ? abs(a.delta) > abs(b.delta) : a.path < b.path
    }

    /// One sentence about the biggest growth, for notifications. `nil` when nothing grew enough,
    /// or the growth may come from settings or from folders MacCare couldn't read before.
    func growthSentence() -> String? {
        guard isLikeForLike, let biggest = grew.first(where: { !$0.readabilityChanged }) else { return nil }
        let when = since.formatted(.relative(presentation: .named))
        return "Since the scan \(when), \(biggest.path) grew \(biggest.delta.formattedBytes)."
    }
}

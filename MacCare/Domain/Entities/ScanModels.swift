import Foundation

/// Options controlling a filesystem scan. Defaults are conservative.
struct ScanOptions: Sendable, Equatable {
    /// Include dot-files and items flagged hidden. On by default so totals match real disk usage.
    var includeHiddenFiles = true
    /// Absolute paths that are skipped entirely (not descended into or counted).
    var excludedPaths: [String] = []
    /// Maximum number of issues kept with full detail. Further issues are only counted.
    var maxRecordedIssues = 1_000
    /// Guards against pathological nesting.
    var maxDepth = 512
    /// Files whose allocated size is at least this are counted as "large" (decimal MB, as in Finder).
    var largeFileThreshold: Int64 = 500_000_000
}

/// A snapshot of scan progress. The total is unknown up front, so progress is reported as counts.
struct ScanProgress: Sendable, Equatable {
    var filesVisited: Int
    var directoriesVisited: Int
    var allocatedBytes: Int64
    var issueCount: Int
    var currentPath: String
    var elapsed: Duration

    static let zero = ScanProgress(
        filesVisited: 0, directoriesVisited: 0, allocatedBytes: 0, issueCount: 0, currentPath: "", elapsed: .zero
    )
}

/// Something that prevented part of a scan from completing. Issues never stop the whole scan.
struct ScanIssue: Identifiable, Sendable, Hashable {
    enum Kind: String, Sendable, Codable {
        /// macOS denied access (sandbox, privacy protection, or POSIX permissions).
        case permissionDenied
        /// The item disappeared while the scan was running.
        case vanished
        case depthLimitReached
        case other

        var title: String {
            switch self {
            case .permissionDenied: "Permission denied"
            case .vanished: "No longer exists"
            case .depthLimitReached: "Nested too deeply"
            case .other: "Couldn't read"
            }
        }

        static func classify(_ error: any Error) -> Kind {
            let nsError = error as NSError
            if let kind = kind(for: nsError) { return kind }
            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError, let kind = kind(for: underlying) {
                return kind
            }
            return .other
        }

        private static func kind(for error: NSError) -> Kind? {
            switch (error.domain, error.code) {
            case (NSCocoaErrorDomain, NSFileReadNoPermissionError),
                 (NSPOSIXErrorDomain, Int(EACCES)),
                 (NSPOSIXErrorDomain, Int(EPERM)):
                return .permissionDenied
            case (NSCocoaErrorDomain, NSFileReadNoSuchFileError),
                 (NSCocoaErrorDomain, NSFileNoSuchFileError),
                 (NSPOSIXErrorDomain, Int(ENOENT)):
                return .vanished
            default:
                return nil
            }
        }
    }

    let id: UUID
    let path: String
    let kind: Kind
    let message: String

    init(path: String, kind: Kind, message: String) {
        self.id = UUID()
        self.path = path
        self.kind = kind
        self.message = message
    }

    init(path: String, error: any Error) {
        self.init(path: path, kind: Kind.classify(error), message: error.localizedDescription)
    }

    /// Order of recorded issues: by path, so a capped list keeps the same issues every scan.
    static func byPath(_ lhs: ScanIssue, _ rhs: ScanIssue) -> Bool {
        if lhs.path != rhs.path { return lhs.path < rhs.path }
        if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
        return lhs.message < rhs.message
    }
}

/// Aggregate counters collected during a scan.
struct ScanStatistics: Sendable, Codable, Equatable {
    /// Non-directory items, including symlinks.
    var fileCount = 0
    /// Directories below the scan root.
    var directoryCount = 0
    var symlinkCount = 0
    var hiddenItemCount = 0
    var hardLinkDuplicateCount = 0
    var excludedItemCount = 0
    var skippedVolumeCount = 0
    var largeFileCount = 0
    var largeFileBytes: Int64 = 0
    /// Allocated bytes per category, counting files only.
    var categoryAllocatedBytes: [FileCategory: Int64] = [:]
    /// Folders and packages stored only in the cloud, which weren't opened.
    var cloudOnlyFolderCount = 0

    init() {}

    /// Adds another part of the same scan's counters, such as one scanned by another worker.
    mutating func add(_ other: ScanStatistics) {
        fileCount += other.fileCount
        directoryCount += other.directoryCount
        symlinkCount += other.symlinkCount
        hiddenItemCount += other.hiddenItemCount
        hardLinkDuplicateCount += other.hardLinkDuplicateCount
        excludedItemCount += other.excludedItemCount
        skippedVolumeCount += other.skippedVolumeCount
        largeFileCount += other.largeFileCount
        largeFileBytes += other.largeFileBytes
        categoryAllocatedBytes.merge(other.categoryAllocatedBytes, uniquingKeysWith: +)
        cloudOnlyFolderCount += other.cloudOnlyFolderCount
    }

    /// Decoded leniently, so summaries saved before a counter was added still load.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        fileCount = value(.fileCount, 0)
        directoryCount = value(.directoryCount, 0)
        symlinkCount = value(.symlinkCount, 0)
        hiddenItemCount = value(.hiddenItemCount, 0)
        hardLinkDuplicateCount = value(.hardLinkDuplicateCount, 0)
        excludedItemCount = value(.excludedItemCount, 0)
        skippedVolumeCount = value(.skippedVolumeCount, 0)
        largeFileCount = value(.largeFileCount, 0)
        largeFileBytes = value(.largeFileBytes, Int64(0))
        categoryAllocatedBytes = value(.categoryAllocatedBytes, [:])
        cloudOnlyFolderCount = value(.cloudOnlyFolderCount, 0)
    }
}

/// The complete result of scanning one folder.
struct ScanResult: Identifiable, Sendable {
    let id: UUID
    let rootURL: URL
    let root: FileNode
    let startedAt: Date
    let duration: Duration
    /// The first `ScanOptions.maxRecordedIssues` issues by path.
    let issues: [ScanIssue]
    let totalIssueCount: Int
    let statistics: ScanStatistics
    let options: ScanOptions

    init(
        id: UUID = UUID(),
        rootURL: URL,
        root: FileNode,
        startedAt: Date,
        duration: Duration,
        issues: [ScanIssue],
        totalIssueCount: Int,
        statistics: ScanStatistics,
        options: ScanOptions
    ) {
        self.id = id
        self.rootURL = rootURL
        self.root = root
        self.startedAt = startedAt
        self.duration = duration
        self.issues = issues
        self.totalIssueCount = totalIssueCount
        self.statistics = statistics
        self.options = options
    }

    /// True when every item under the root could be read.
    var isComplete: Bool { totalIssueCount == 0 }
}

extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

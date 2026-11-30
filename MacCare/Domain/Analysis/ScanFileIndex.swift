import Foundation

/// Every file in a scan result, flattened so it can be filtered by size and age quickly.
///
/// Packages (such as `.app` bundles or Photos libraries) are listed as single items and never
/// opened, so their internal files can't be picked out and removed one by one. Symbolic links and
/// extra hard links are left out: removing them frees no space.
///
/// Entries reference their `FileNode` and the index of their enclosing folder's path rather than
/// storing a full path each, which keeps memory reasonable for scans with millions of files.
struct ScanFileIndex: Sendable {
    struct Entry: Sendable {
        let node: FileNode
        let folderIndex: Int
        /// The item, or a folder it's inside, is hidden.
        let isHidden: Bool
    }

    let resultID: UUID
    /// The tree this index was built from. A different root means the result changed.
    let root: FileNode
    let rootURL: URL
    /// Absolute paths of the folders that contain entries. Index 0 is the scan root.
    let folderPaths: [String]
    let entries: [Entry]

    /// Builds the index on a background thread. Checks for cancellation as it goes.
    @concurrent
    static func build(from result: ScanResult) async throws -> ScanFileIndex {
        try make(from: result)
    }

    static func make(from result: ScanResult) throws -> ScanFileIndex {
        var folderPaths = [result.rootURL.path]
        var entries: [Entry] = []
        entries.reserveCapacity(result.statistics.fileCount)

        // Iterative depth-first walk, so deep trees can't overflow the stack.
        var stack: [(node: FileNode, folderIndex: Int, isHidden: Bool)] = [(result.root, 0, false)]
        var visited = 0
        while let folder = stack.popLast() {
            for child in folder.node.children {
                visited += 1
                if visited % 20_000 == 0 { try Task.checkCancellation() }

                let folderIndex = folder.folderIndex
                let isHidden = folder.isHidden || child.flags.contains(.hidden)
                switch child.kind {
                case .directory:
                    guard !child.children.isEmpty else { continue }
                    folderPaths.append(Self.join(folderPaths[folderIndex], child.name))
                    stack.append((child, folderPaths.count - 1, isHidden))
                case .package:
                    entries.append(Entry(node: child, folderIndex: folderIndex, isHidden: isHidden))
                case .file:
                    guard !child.flags.contains(.hardLinkDuplicate) else { continue }
                    entries.append(Entry(node: child, folderIndex: folderIndex, isHidden: isHidden))
                case .symlink:
                    continue
                }
            }
        }
        return ScanFileIndex(resultID: result.id, root: result.root, rootURL: result.rootURL, folderPaths: folderPaths, entries: entries)
    }

    /// Whether this index still describes `result`.
    func isCurrent(for result: ScanResult) -> Bool {
        resultID == result.id && root === result.root
    }

    func path(of entry: Entry) -> String {
        Self.join(folderPaths[entry.folderIndex], entry.node.name)
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/" + name : folder + "/" + name
    }
}

/// How long ago a file was last modified, in ranges used for the age chart.
enum FileAgeBucket: Int, CaseIterable, Identifiable, Sendable, Comparable {
    case underOneMonth
    case oneToSixMonths
    case sixToTwelveMonths
    case oneToTwoYears
    case twoToFiveYears
    case overFiveYears
    case unknown

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .underOneMonth: "< 1 month"
        case .oneToSixMonths: "1–6 months"
        case .sixToTwelveMonths: "6–12 months"
        case .oneToTwoYears: "1–2 years"
        case .twoToFiveYears: "2–5 years"
        case .overFiveYears: "5+ years"
        case .unknown: "Unknown"
        }
    }

    /// Ages are measured in whole days. A month is 30 days and a year is 365.
    static func bucket(for date: Date?, now: Date) -> FileAgeBucket {
        guard let date else { return .unknown }
        let days = now.timeIntervalSince(date) / 86_400
        switch days {
        case ..<30: return .underOneMonth
        case ..<180: return .oneToSixMonths
        case ..<365: return .sixToTwelveMonths
        case ..<730: return .oneToTwoYears
        case ..<1_825: return .twoToFiveYears
        default: return .overFiveYears
        }
    }

    static func < (lhs: FileAgeBucket, rhs: FileAgeBucket) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Which files the Large & Old Files search shows. All conditions must match.
struct LargeOldFilesCriteria: Sendable, Equatable, Hashable {
    /// Allocated size of at least this many bytes. Zero matches any size.
    var minimumSize: Int64 = 100_000_000
    /// Not modified for at least this many days. `nil` matches any date. Files without a
    /// modification date never match an age condition, because their age isn't known.
    var notModifiedForDays: Int?
    var category: FileCategory?
    var includeHidden = true
    var searchText = ""

    static let sizeChoices: [Int64] = [0, 10_000_000, 50_000_000, 100_000_000, 250_000_000, 500_000_000, 1_000_000_000, 5_000_000_000]
    static let ageChoices: [Int?] = [nil, 30, 90, 180, 365, 730, 1_825]

    var hasCondition: Bool { minimumSize > 0 || notModifiedForDays != nil }

    func matches(_ entry: ScanFileIndex.Entry, cutoff: Date?, search: String) -> Bool {
        let node = entry.node
        if node.allocatedSize < minimumSize { return false }
        if let cutoff {
            guard let date = node.modificationDate, date <= cutoff else { return false }
        }
        if let category, node.category != category { return false }
        if !includeHidden && entry.isHidden { return false }
        if !search.isEmpty && !node.name.localizedStandardContains(search) { return false }
        return true
    }

    func cutoff(now: Date) -> Date? {
        notModifiedForDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
    }
}

/// The result of filtering a `ScanFileIndex`.
struct LargeOldFilesReport: Sendable {
    struct Row: Identifiable, Sendable {
        let node: FileNode
        let path: String
        /// The enclosing folder, relative to the scan root. Empty for items directly in the root.
        let relativeFolder: String
        let isHidden: Bool

        var id: String { path }
        var name: String { node.name }
        var allocatedSize: Int64 { node.allocatedSize }
        var modificationDate: Date? { node.modificationDate }
        var sortDate: Date { node.sortDate }
        var categoryName: String { node.category.displayName }
        var url: URL { URL(filePath: path, directoryHint: node.isContainer ? .isDirectory : .notDirectory) }
        /// Items inside hidden folders count as hidden, so the Trash review warns about them too.
        var selectedItem: SelectedItem {
            let item = SelectedItem(node: node, url: url)
            return SelectedItem(
                identity: item.identity, name: item.name, category: item.category,
                allocatedSize: item.allocatedSize, isSizeKnown: item.isSizeKnown, isHidden: isHidden
            )
        }
    }

    struct BucketTotal: Identifiable, Sendable, Equatable {
        let bucket: FileAgeBucket
        let count: Int
        let bytes: Int64
        var id: FileAgeBucket { bucket }
    }

    let criteria: LargeOldFilesCriteria
    /// The scan result the rows come from.
    let resultID: UUID
    let generatedAt: Date
    /// The largest matches, up to the limit, largest first.
    let rows: [Row]
    let matchCount: Int
    let matchBytes: Int64
    /// Files and packages in the index, before filtering.
    let indexedCount: Int
    let indexedBytes: Int64
    /// Matches grouped by age, in bucket order. Buckets with no matches are included.
    let ageBuckets: [BucketTotal]

    var isTruncated: Bool { rows.count < matchCount }
    var largestSize: Int64 { rows.first?.allocatedSize ?? 0 }

    static let defaultRowLimit = 5_000

    /// Filters on a background thread. Checks for cancellation as it goes.
    @concurrent
    static func build(
        index: ScanFileIndex,
        criteria: LargeOldFilesCriteria,
        now: Date = Date(),
        rowLimit: Int = defaultRowLimit
    ) async throws -> LargeOldFilesReport {
        try make(index: index, criteria: criteria, now: now, rowLimit: rowLimit)
    }

    static func make(
        index: ScanFileIndex,
        criteria: LargeOldFilesCriteria,
        now: Date = Date(),
        rowLimit: Int = defaultRowLimit
    ) throws -> LargeOldFilesReport {
        let cutoff = criteria.cutoff(now: now)
        let search = criteria.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var matches: [Int] = []
        var matchBytes: Int64 = 0
        var indexedBytes: Int64 = 0
        var bucketCounts = [Int](repeating: 0, count: FileAgeBucket.allCases.count)
        var bucketBytes = [Int64](repeating: 0, count: FileAgeBucket.allCases.count)

        for (position, entry) in index.entries.enumerated() {
            if position % 50_000 == 0 { try Task.checkCancellation() }
            let size = entry.node.allocatedSize
            indexedBytes += size
            guard criteria.matches(entry, cutoff: cutoff, search: search) else { continue }
            matches.append(position)
            matchBytes += size
            let bucket = FileAgeBucket.bucket(for: entry.node.modificationDate, now: now).rawValue
            bucketCounts[bucket] += 1
            bucketBytes[bucket] += size
        }

        try Task.checkCancellation()
        let entries = index.entries
        matches.sort { lhs, rhs in
            let left = entries[lhs].node, right = entries[rhs].node
            if left.allocatedSize != right.allocatedSize { return left.allocatedSize > right.allocatedSize }
            return left.name < right.name
        }

        let rootPath = index.folderPaths[0]
        let rows = matches.prefix(max(0, rowLimit)).map { position -> Row in
            let entry = entries[position]
            let folder = index.folderPaths[entry.folderIndex]
            return Row(
                node: entry.node,
                path: index.path(of: entry),
                relativeFolder: relativePath(folder, under: rootPath),
                isHidden: entry.isHidden
            )
        }

        return LargeOldFilesReport(
            criteria: criteria,
            resultID: index.resultID,
            generatedAt: now,
            rows: rows,
            matchCount: matches.count,
            matchBytes: matchBytes,
            indexedCount: entries.count,
            indexedBytes: indexedBytes,
            ageBuckets: FileAgeBucket.allCases.map {
                BucketTotal(bucket: $0, count: bucketCounts[$0.rawValue], bytes: bucketBytes[$0.rawValue])
            }
        )
    }

    private static func relativePath(_ folder: String, under root: String) -> String {
        guard folder != root else { return "" }
        let prefix = root == "/" ? "/" : root + "/"
        return folder.hasPrefix(prefix) ? String(folder.dropFirst(prefix.count)) : folder
    }
}

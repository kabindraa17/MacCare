import CoreGraphics
import Foundation
import Testing
@testable import MacCare

// MARK: - Fixtures

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func daysAgo(_ days: Double) -> Date {
    now.addingTimeInterval(-days * 86_400)
}

private func file(
    _ name: String,
    _ size: Int64,
    modified: Date? = now,
    category: FileCategory = .other,
    flags: FileNode.Flags = []
) -> FileNode {
    .leaf(name: name, kind: .file, category: category, flags: flags, logicalSize: size, allocatedSize: size, modificationDate: modified)
}

private func folder(
    _ name: String,
    kind: FileNode.Kind = .directory,
    category: FileCategory = .other,
    flags: FileNode.Flags = [],
    modified: Date? = now,
    _ children: [FileNode]
) -> FileNode {
    .container(name: name, kind: kind, category: category, flags: flags, modificationDate: modified, children: children.sorted(by: FileNode.largestFirst))
}

private func result(_ root: FileNode, at path: String = "/Users/test/Home") -> ScanResult {
    ScanResult(
        rootURL: URL(filePath: path, directoryHint: .isDirectory),
        root: root,
        startedAt: now,
        duration: .seconds(1),
        issues: [],
        totalIssueCount: 0,
        statistics: ScanStatistics(),
        options: ScanOptions()
    )
}

/// A small home folder with a mix of sizes, ages, kinds and special items.
private func sampleResult() -> ScanResult {
    let root = folder("Home", [
        file("movie.mov", 4_000_000_000, modified: daysAgo(800), category: .video),
        file("recent.zip", 900_000_000, modified: daysAgo(2), category: .archives),
        file("undated.bin", 300_000_000, modified: nil),
        folder("Documents", [
            file("Report.PDF", 150_000_000, modified: daysAgo(400), category: .documents),
            file("notes.txt", 1_000, modified: daysAgo(3_000), category: .documents),
            folder("Empty", []),
        ]),
        folder(".cache", flags: .hidden, [
            file("blob.dat", 600_000_000, modified: daysAgo(100)),
        ]),
        file(".hidden-big", 200_000_000, modified: daysAgo(50), flags: .hidden),
        // A package's age is its own modification date, as in Finder.
        folder("Big.app", kind: .package, category: .applications, modified: daysAgo(900), [
            file("Contents-binary", 700_000_000, modified: daysAgo(900), category: .applications),
        ]),
        file("link-dup", 500_000_000, modified: daysAgo(900), flags: .hardLinkDuplicate),
        .leaf(name: "shortcut", kind: .symlink, category: .other, flags: [], logicalSize: 10, allocatedSize: 10, modificationDate: daysAgo(900)),
    ])
    return result(root)
}

private func report(
    _ result: ScanResult,
    _ configure: (inout LargeOldFilesCriteria) -> Void = { _ in },
    rowLimit: Int = LargeOldFilesReport.defaultRowLimit
) throws -> LargeOldFilesReport {
    var criteria = LargeOldFilesCriteria()
    criteria.minimumSize = 0
    configure(&criteria)
    let index = try ScanFileIndex.make(from: result)
    return try LargeOldFilesReport.make(index: index, criteria: criteria, now: now, rowLimit: rowLimit)
}

// MARK: - Treemap layout

@Suite("Treemap layout")
struct TreemapLayoutTests {
    private func assertValid(_ frames: [CGRect], values: [Double], in bounds: CGRect, sourceLocation: SourceLocation = #_sourceLocation) {
        let total = values.filter { $0 > 0 }.reduce(0, +)
        let boundsArea = Double(bounds.width * bounds.height)
        for (frame, value) in zip(frames, values) {
            if value <= 0 {
                #expect(frame == .zero, sourceLocation: sourceLocation)
                continue
            }
            // Inside the bounds (allowing for floating-point rounding).
            #expect(frame.minX >= bounds.minX - 0.001 && frame.maxX <= bounds.maxX + 0.001, sourceLocation: sourceLocation)
            #expect(frame.minY >= bounds.minY - 0.001 && frame.maxY <= bounds.maxY + 0.001, sourceLocation: sourceLocation)
            // Area proportional to value.
            let expected = boundsArea * value / total
            #expect(abs(Double(frame.width * frame.height) - expected) <= max(0.01, expected * 0.001), sourceLocation: sourceLocation)
        }
        // No two rectangles overlap.
        let placed = frames.filter { $0.width > 0 && $0.height > 0 }
        for i in placed.indices {
            for j in placed.indices where j > i {
                let overlap = placed[i].intersection(placed[j])
                #expect(overlap.isNull || overlap.width * overlap.height < 0.001, sourceLocation: sourceLocation)
            }
        }
    }

    @Test("Areas are proportional, inside the bounds and don't overlap")
    func proportionalAreas() {
        let values: [Double] = [6, 6, 4, 3, 2, 2, 1]
        let bounds = CGRect(x: 10, y: 20, width: 600, height: 400)
        let frames = TreemapLayout.squarify(values, in: bounds)
        #expect(frames.count == values.count)
        assertValid(frames, values: values, in: bounds)
    }

    @Test("Equal values in a square make equal squares")
    func equalSquares() {
        let frames = TreemapLayout.squarify([1, 1, 1, 1], in: CGRect(x: 0, y: 0, width: 100, height: 100))
        for frame in frames {
            #expect(abs(frame.width - 50) < 0.001)
            #expect(abs(frame.height - 50) < 0.001)
        }
    }

    @Test("Rectangles stay reasonably square")
    func aspectRatios() {
        let values = (1...40).map { Double(41 - $0) }
        let frames = TreemapLayout.squarify(values, in: CGRect(x: 0, y: 0, width: 800, height: 500))
        let worst = frames.map { max($0.width / $0.height, $0.height / $0.width) }.max() ?? 0
        #expect(worst < 4)
    }

    @Test("Zero, negative and non-finite values get empty rectangles; others still fill the space")
    func zeroValues() {
        let values: [Double] = [5, 0, -3, .nan, 5]
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
        let frames = TreemapLayout.squarify(values, in: bounds)
        #expect(frames[1] == .zero && frames[2] == .zero && frames[3] == .zero)
        let filled = frames[0].width * frames[0].height + frames[4].width * frames[4].height
        #expect(abs(filled - 20_000) < 0.01)
    }

    @Test("Empty input or empty bounds produce no rectangles")
    func emptyCases() {
        #expect(TreemapLayout.squarify([], in: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
        #expect(TreemapLayout.squarify([1, 2], in: .zero) == [.zero, .zero])
        #expect(TreemapLayout.squarify([0, 0], in: CGRect(x: 0, y: 0, width: 10, height: 10)) == [.zero, .zero])
    }

    @Test("Small and excess items are combined into one tile; empty items are left out")
    func treemapItems() {
        let root = folder("Root", [
            file("a", 600), file("b", 300), file("c", 60), file("d", 30), file("e", 9), file("f", 1), file("empty", 0),
        ])

        let all = TreemapItem.items(for: root, maximumCount: 100, minimumFraction: 0)
        #expect(all.compactMap(\.node?.name) == ["a", "b", "c", "d", "e", "f"])

        // Below 2% of 1,000 bytes: e and f are combined.
        let bySize = TreemapItem.items(for: root, maximumCount: 100, minimumFraction: 0.02)
        #expect(bySize.compactMap(\.node?.name) == ["a", "b", "c", "d"])
        if case .smallerItems(let count) = bySize.last?.content {
            #expect(count == 2)
        } else {
            Issue.record("Expected a combined tile")
        }
        #expect(bySize.last?.bytes == 10)
        #expect(bySize.reduce(0) { $0 + $1.bytes } == root.allocatedSize)

        // Only the first three fit; the rest are combined.
        let byCount = TreemapItem.items(for: root, maximumCount: 3, minimumFraction: 0)
        #expect(byCount.count == 4)
        #expect(byCount.last?.bytes == 40)

        // A single leftover is shown as itself, not as "1 smaller item".
        let one = TreemapItem.items(for: root, maximumCount: 5, minimumFraction: 0)
        #expect(one.compactMap(\.node?.name) == ["a", "b", "c", "d", "e", "f"])

        #expect(TreemapItem.items(for: folder("Nothing", [file("zero", 0)])).isEmpty)
    }
}

// MARK: - File index

@Suite("Scan file index")
struct ScanFileIndexTests {
    @Test("Lists files and packages with full paths; skips package contents, symlinks, extra hard links and empty folders")
    func contents() throws {
        let index = try ScanFileIndex.make(from: sampleResult())
        let paths = Set(index.entries.map { index.path(of: $0) })
        #expect(paths == [
            "/Users/test/Home/movie.mov",
            "/Users/test/Home/recent.zip",
            "/Users/test/Home/undated.bin",
            "/Users/test/Home/Documents/Report.PDF",
            "/Users/test/Home/Documents/notes.txt",
            "/Users/test/Home/.cache/blob.dat",
            "/Users/test/Home/.hidden-big",
            "/Users/test/Home/Big.app",
        ])
        #expect(!index.folderPaths.contains("/Users/test/Home/Documents/Empty"))
    }

    @Test("Items inside hidden folders count as hidden")
    func hiddenPropagation() throws {
        let index = try ScanFileIndex.make(from: sampleResult())
        let hidden = Set(index.entries.filter(\.isHidden).map(\.node.name))
        #expect(hidden == ["blob.dat", ".hidden-big"])
    }

    @Test("Paths are correct when the scan root is the volume root")
    func volumeRoot() throws {
        let index = try ScanFileIndex.make(from: result(folder("/", [folder("tmp", [file("x", 5)])]), at: "/"))
        #expect(index.entries.map { index.path(of: $0) } == ["/tmp/x"])
    }

    @Test("An index goes stale when the result's tree changes")
    func staleness() throws {
        let original = sampleResult()
        let index = try ScanFileIndex.make(from: original)
        #expect(index.isCurrent(for: original))
        let updated = original.removing(paths: ["/Users/test/Home/movie.mov"])
        #expect(!index.isCurrent(for: updated))
    }

    @Test("Building stops when cancelled")
    func cancellation() async throws {
        let children = (0..<50_000).map { file("f\($0)", 1) }
        let big = result(folder("Big", children))
        let task = Task { try await ScanFileIndex.build(from: big) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

// MARK: - Large & Old Files report

@Suite("Large and old files")
struct LargeOldFilesReportTests {
    @Test("Age buckets use whole-day boundaries")
    func ageBuckets() {
        #expect(FileAgeBucket.bucket(for: nil, now: now) == .unknown)
        #expect(FileAgeBucket.bucket(for: now.addingTimeInterval(3_600), now: now) == .underOneMonth)
        #expect(FileAgeBucket.bucket(for: daysAgo(29.9), now: now) == .underOneMonth)
        #expect(FileAgeBucket.bucket(for: daysAgo(30), now: now) == .oneToSixMonths)
        #expect(FileAgeBucket.bucket(for: daysAgo(180), now: now) == .sixToTwelveMonths)
        #expect(FileAgeBucket.bucket(for: daysAgo(365), now: now) == .oneToTwoYears)
        #expect(FileAgeBucket.bucket(for: daysAgo(730), now: now) == .twoToFiveYears)
        #expect(FileAgeBucket.bucket(for: daysAgo(1_825), now: now) == .overFiveYears)
    }

    @Test("Rows are largest first, with folders relative to the scan root")
    func ordering() throws {
        let report = try report(sampleResult())
        #expect(report.rows.map(\.name) == [
            "movie.mov", "recent.zip", "Big.app", "blob.dat", "undated.bin", ".hidden-big", "Report.PDF", "notes.txt",
        ])
        #expect(report.matchCount == 8)
        #expect(report.indexedCount == 8)
        #expect(report.rows.first { $0.name == "Report.PDF" }?.relativeFolder == "Documents")
        #expect(report.rows.first { $0.name == "movie.mov" }?.relativeFolder == "")
        #expect(report.rows.first { $0.name == "Big.app" }?.selectedItem.kind == .package)
    }

    @Test("Minimum size filter")
    func sizeFilter() throws {
        let report = try report(sampleResult()) { $0.minimumSize = 600_000_000 }
        #expect(report.rows.map(\.name) == ["movie.mov", "recent.zip", "Big.app", "blob.dat"])
        #expect(report.matchBytes == 4_000_000_000 + 900_000_000 + 700_000_000 + 600_000_000)
    }

    @Test("Age filter uses modification dates and leaves out files with no date")
    func ageFilter() throws {
        let report = try report(sampleResult()) { $0.notModifiedForDays = 365 }
        #expect(Set(report.rows.map(\.name)) == ["movie.mov", "Big.app", "Report.PDF", "notes.txt"])
        #expect(!report.rows.contains { $0.name == "undated.bin" })
    }

    @Test("Size and age conditions combine")
    func combined() throws {
        let report = try report(sampleResult()) {
            $0.minimumSize = 100_000_000
            $0.notModifiedForDays = 365
        }
        #expect(report.rows.map(\.name) == ["movie.mov", "Big.app", "Report.PDF"])
    }

    @Test("Kind, hidden and name search filters")
    func otherFilters() throws {
        let sample = sampleResult()
        #expect(try report(sample) { $0.category = .documents }.rows.map(\.name) == ["Report.PDF", "notes.txt"])
        #expect(try report(sample) { $0.category = .applications }.rows.map(\.name) == ["Big.app"])

        let visible = try report(sample) { $0.includeHidden = false }
        #expect(!visible.rows.contains { $0.name == "blob.dat" || $0.name == ".hidden-big" })
        #expect(visible.matchCount == 6)

        #expect(try report(sample) { $0.searchText = "  report " }.rows.map(\.name) == ["Report.PDF"])
        #expect(try report(sample) { $0.searchText = "nothing-matches" }.rows.isEmpty)
    }

    @Test("Totals count every match even when rows are limited")
    func truncation() throws {
        let report = try report(sampleResult(), rowLimit: 3)
        #expect(report.rows.count == 3)
        #expect(report.matchCount == 8)
        #expect(report.isTruncated)
        #expect(report.rows.map(\.name) == ["movie.mov", "recent.zip", "Big.app"])
        #expect(report.matchBytes == report.indexedBytes)
    }

    @Test("Age chart totals add up to the matches")
    func bucketTotals() throws {
        let report = try report(sampleResult())
        #expect(report.ageBuckets.map(\.bucket) == FileAgeBucket.allCases)
        #expect(report.ageBuckets.reduce(0) { $0 + $1.count } == report.matchCount)
        #expect(report.ageBuckets.reduce(0) { $0 + $1.bytes } == report.matchBytes)
        let byBucket = Dictionary(uniqueKeysWithValues: report.ageBuckets.map { ($0.bucket, $0.count) })
        #expect(byBucket[.underOneMonth] == 1)   // recent.zip
        #expect(byBucket[.oneToSixMonths] == 2)  // blob.dat, .hidden-big
        #expect(byBucket[.oneToTwoYears] == 1)   // Report.PDF
        #expect(byBucket[.twoToFiveYears] == 2)  // movie.mov, Big.app
        #expect(byBucket[.overFiveYears] == 1)   // notes.txt
        #expect(byBucket[.unknown] == 1)         // undated.bin
    }

    @Test("Finds large and old files in a real scan")
    func realScan() async throws {
        let tmp = try TemporaryDirectory()
        let old = Date().addingTimeInterval(-400 * 86_400)
        try tmp.makeFile("old-large.bin", size: 300_000, modified: old)
        try tmp.makeFile("new-large.bin", size: 300_000)
        try tmp.makeFile("nested/old-small.txt", size: 100, modified: old)

        let scanned = try await FileSystemScanner().scan(root: tmp.url, options: ScanOptions(), progress: { _ in })
        let index = try await ScanFileIndex.build(from: scanned)

        var criteria = LargeOldFilesCriteria()
        criteria.minimumSize = 200_000
        criteria.notModifiedForDays = 365
        let report = try await LargeOldFilesReport.build(index: index, criteria: criteria)
        #expect(report.rows.map(\.name) == ["old-large.bin"])
        #expect(report.rows.first?.url.standardizedFileURL == tmp.url.appending(path: "old-large.bin").standardizedFileURL)

        criteria.minimumSize = 0
        let oldOnly = try await LargeOldFilesReport.build(index: index, criteria: criteria)
        #expect(Set(oldOnly.rows.map(\.name)) == ["old-large.bin", "old-small.txt"])
        #expect(oldOnly.rows.first { $0.name == "old-small.txt" }?.relativeFolder == "nested")
    }
}

// MARK: - View models

@Suite("Storage analysis view models")
@MainActor
struct StorageAnalysisViewModelTests {
    @Test("Large & Old Files refreshes for new criteria and after items move to the Trash")
    func refresh() async throws {
        let model = LargeOldFilesViewModel()
        model.criteria.minimumSize = 500_000_000
        let original = sampleResult()

        await model.refresh(for: original, now: now, debounce: .zero)
        #expect(model.report?.rows.map(\.name) == ["movie.mov", "recent.zip", "Big.app", "blob.dat"])
        #expect(!model.isWorking)

        model.tableSelection = ["/Users/test/Home/movie.mov", "/Users/test/Home/recent.zip"]
        let updated = original.removing(paths: ["/Users/test/Home/movie.mov"])
        #expect(model.refreshKey(for: updated) != model.refreshKey(for: original))
        await model.refresh(for: updated, now: now, debounce: .zero)
        #expect(model.report?.rows.map(\.name) == ["recent.zip", "Big.app", "blob.dat"])
        // Highlighted rows that no longer exist are dropped.
        #expect(model.tableSelection == ["/Users/test/Home/recent.zip"])

        model.criteria.notModifiedForDays = 365
        await model.refresh(for: updated, now: now, debounce: .zero)
        #expect(model.report?.rows.map(\.name) == ["Big.app"])
    }

    @Test("Large & Old Files sorts rows without changing the report")
    func sorting() async throws {
        let model = LargeOldFilesViewModel()
        model.criteria.minimumSize = 0
        await model.refresh(for: sampleResult(), now: now, debounce: .zero)

        model.sortOrder = [KeyPathComparator(\LargeOldFilesReport.Row.name)]
        let names = model.sortedRows.map(\.name)
        #expect(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        #expect(model.report?.rows.first?.name == "movie.mov")

        model.sortOrder = [KeyPathComparator(\LargeOldFilesReport.Row.sortDate)]
        #expect(model.sortedRows.first?.name == "undated.bin")
    }

    @Test("A different scan's rows are never shown")
    func differentScan() async throws {
        let model = LargeOldFilesViewModel()
        model.criteria.minimumSize = 0
        await model.refresh(for: sampleResult(), now: now, debounce: .zero)
        #expect(model.report != nil)

        let other = result(folder("Other", [file("only.bin", 10)]), at: "/Volumes/Other")
        await model.refresh(for: other, now: now, debounce: .zero)
        #expect(model.report?.rows.map(\.path) == ["/Volumes/Other/only.bin"])
    }

    @Test("Storage Analyzer opens the folder containing an item and highlights it")
    func showItem() throws {
        let sample = sampleResult()
        let model = StorageAnalyzerViewModel()

        #expect(model.showItem(atPath: "/Users/test/Home/Documents/Report.PDF", in: sample))
        #expect(model.pathNames == ["Documents"])
        let documents = try #require(sample.root.child(named: "Documents"))
        let report = try #require(documents.child(named: "Report.PDF"))
        #expect(model.tableSelection == [report.id])
        #expect(model.currentNode(in: sample) === documents)

        #expect(model.showItem(atPath: "/Users/test/Home/movie.mov", in: sample))
        #expect(model.pathNames.isEmpty)

        // Missing or outside paths leave the position unchanged.
        #expect(!model.showItem(atPath: "/Users/test/Home/Documents/missing.txt", in: sample))
        #expect(!model.showItem(atPath: "/Users/other/file", in: sample))
        #expect(!model.showItem(atPath: "/Users/test/Home", in: sample))
        #expect(model.pathNames.isEmpty)
    }
}

@Suite("Large and old files selection")
struct LargeOldFilesSelectionTests {
    @Test("Rows inside hidden folders are selected as hidden, so the Trash review warns about them")
    func hiddenSelection() throws {
        let report = try report(sampleResult())
        let blob = try #require(report.rows.first { $0.name == "blob.dat" })
        #expect(blob.selectedItem.isHidden)
        #expect(blob.selectedItem.identity.logicalSize == 600_000_000)
        let plan = CleanupPlan(selection: [blob.selectedItem], source: .largeOldFiles)
        #expect(plan.warnings().contains { $0.contains("hidden") })
        #expect(try #require(report.rows.first { $0.name == "movie.mov" }).selectedItem.isHidden == false)
    }

    @Test("A report is only offered for the scan it came from")
    @MainActor
    func reportOwnership() async throws {
        let model = LargeOldFilesViewModel()
        let sample = sampleResult()
        await model.refresh(for: sample, now: now, debounce: .zero)
        #expect(model.report(for: sample) != nil)
        #expect(model.report(for: result(folder("Other", []), at: "/tmp/other")) == nil)
        // An update after moving items to the Trash keeps the same scan.
        #expect(model.report(for: sample.removing(paths: ["/Users/test/Home/movie.mov"])) != nil)
    }
}

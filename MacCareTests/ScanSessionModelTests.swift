import Foundation
import Testing
@testable import MacCare

private actor InMemorySummaryRepository: ScanSummaryRepository {
    private(set) var saved: [ScanSummary] = []
    func loadRecent() -> [ScanSummary] { saved }
    func save(_ summary: ScanSummary) { saved.insert(summary, at: 0) }
}

/// Scanner that blocks until cancelled, so cancellation can be tested without timing races.
private struct BlockingScanner: FileSystemScanning {
    func scan(root: URL, options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Scans normally the first time, then blocks until cancelled.
private actor ScanOnceThenBlockScanner: FileSystemScanning {
    private var hasScanned = false

    func scan(root: URL, options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        if !hasScanned {
            hasScanned = true
            return try await FileSystemScanner().scan(root: root, options: options, progress: progress)
        }
        return try await BlockingScanner().scan(root: root, options: options, progress: progress)
    }
}

@Suite("ScanSessionModel")
@MainActor
struct ScanSessionModelTests {
    private func makeLocation(_ url: URL) -> ScanLocation {
        ScanLocation(id: UUID(), displayName: url.lastPathComponent, path: url.path, bookmarkData: Data(), addedAt: Date())
    }

    @Test("A completed scan publishes its result and records a summary")
    func completesScan() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("a.bin", size: 2_000)
        let summaries = InMemorySummaryRepository()
        let useCase = ScanLocationUseCase(
            scanner: FileSystemScanner(),
            access: FixedLocationAccess(root: tmp.url),
            summaries: summaries
        )
        let model = ScanSessionModel(useCase: useCase, summaries: summaries, errors: ErrorCenter())
        let location = makeLocation(tmp.url)

        model.start(location)
        #expect(model.isScanning)
        await model.waitForCurrentScan()

        guard case .completed(let scanned, let result) = model.phase else {
            Issue.record("Expected a completed phase, got \(model.phase)")
            return
        }
        #expect(scanned.id == location.id)
        #expect(result.root.logicalSize == 2_000)
        #expect(model.lastSummary?.id == result.id)
        #expect(await summaries.saved.count == 1)
    }

    @Test("Cancelling a scan ends in the cancelled phase without saving a summary")
    func cancelsScan() async throws {
        let tmp = try TemporaryDirectory()
        let summaries = InMemorySummaryRepository()
        let useCase = ScanLocationUseCase(
            scanner: BlockingScanner(),
            access: FixedLocationAccess(root: tmp.url),
            summaries: summaries
        )
        let model = ScanSessionModel(useCase: useCase, summaries: summaries, errors: ErrorCenter())

        model.start(makeLocation(tmp.url))
        model.cancel()
        await model.waitForCurrentScan()

        guard case .cancelled = model.phase else {
            Issue.record("Expected a cancelled phase, got \(model.phase)")
            return
        }
        #expect(model.lastSummary == nil)
        #expect(await summaries.saved.isEmpty)
    }

    @Test("Cancelling a rescan brings back the previous results")
    func cancellingRescanKeepsPreviousResult() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("a.bin", size: 2_000)
        let summaries = InMemorySummaryRepository()
        let useCase = ScanLocationUseCase(
            scanner: ScanOnceThenBlockScanner(),
            access: FixedLocationAccess(root: tmp.url),
            summaries: summaries
        )
        let model = ScanSessionModel(useCase: useCase, summaries: summaries, errors: ErrorCenter())
        let location = makeLocation(tmp.url)

        model.start(location)
        await model.waitForCurrentScan()
        guard case .completed(_, let first) = model.phase else {
            Issue.record("Expected the first scan to complete, got \(model.phase)")
            return
        }

        model.start(location)
        #expect(model.isScanning)
        model.cancel()
        await model.waitForCurrentScan()

        guard case .completed(let restoredLocation, let restored) = model.phase else {
            Issue.record("Expected the previous result after cancelling, got \(model.phase)")
            return
        }
        #expect(restoredLocation.id == location.id)
        #expect(restored.id == first.id)
        #expect(await summaries.saved.count == 1)
    }

    @Test("A failing scan reports the error")
    func failedScan() async throws {
        let tmp = try TemporaryDirectory()
        let summaries = InMemorySummaryRepository()
        let useCase = ScanLocationUseCase(
            scanner: FileSystemScanner(),
            access: FixedLocationAccess(root: tmp.path("missing")),
            summaries: summaries
        )
        let model = ScanSessionModel(useCase: useCase, summaries: summaries, errors: ErrorCenter())

        model.start(makeLocation(tmp.url))
        await model.waitForCurrentScan()

        guard case .failed = model.phase else {
            Issue.record("Expected a failed phase, got \(model.phase)")
            return
        }
    }
}

@Suite("StorageAnalyzerViewModel")
@MainActor
struct StorageAnalyzerViewModelTests {
    @Test("Drill-down navigation and breadcrumbs follow opened folders")
    func drillDown() {
        let leafNode = FileNode.leaf(name: "f", kind: .file, category: .other, flags: [], logicalSize: 1, allocatedSize: 1, modificationDate: nil)
        let child = FileNode.container(name: "child", kind: .directory, category: .other, flags: [], modificationDate: nil, children: [leafNode])
        let root = FileNode.container(name: "root", kind: .directory, category: .other, flags: [], modificationDate: nil, children: [child])
        let result = ScanResult(
            rootURL: URL(filePath: "/tmp/root"), root: root, startedAt: Date(), duration: .zero,
            issues: [], totalIssueCount: 0, statistics: ScanStatistics(), options: ScanOptions()
        )
        let model = StorageAnalyzerViewModel()

        model.open(leafNode, in: result) // Files can't be opened as folders.
        #expect(model.currentNode(in: result) === root)

        model.open(child, in: result)
        #expect(model.currentNode(in: result) === child)
        #expect(model.breadcrumbs(in: result).map(\.name) == ["root", "child"])
        #expect(model.url(of: leafNode, in: result).path == "/tmp/root/child/f")

        model.navigate(toDepth: 0, in: result)
        #expect(model.currentNode(in: result) === root)
    }

    @Test("A new scan result resets the drill-down position")
    func resetsForNewResult() {
        let child = FileNode.container(name: "child", kind: .directory, category: .other, flags: [], modificationDate: nil, children: [])
        let root = FileNode.container(name: "root", kind: .directory, category: .other, flags: [], modificationDate: nil, children: [child])
        func makeResult() -> ScanResult {
            ScanResult(rootURL: URL(filePath: "/tmp/root"), root: root, startedAt: Date(), duration: .zero,
                       issues: [], totalIssueCount: 0, statistics: ScanStatistics(), options: ScanOptions())
        }
        let first = makeResult()
        let second = makeResult()
        let model = StorageAnalyzerViewModel()

        model.open(child, in: first)
        #expect(model.currentNode(in: first) === child)
        #expect(model.currentNode(in: second) === root)
    }
}

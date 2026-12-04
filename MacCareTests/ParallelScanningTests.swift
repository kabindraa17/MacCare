import Foundation
import Testing
@testable import MacCare

@Suite("Parallel scanning")
struct ParallelScanningTests {
    /// A tree with many folders of different depths and sizes, a package, hidden items, symlinks,
    /// hard links across folders, an excluded folder and an empty one.
    private func makeTree() throws -> TemporaryDirectory {
        let tmp = try TemporaryDirectory()
        for top in 0..<6 {
            for middle in 0..<(top + 2) {
                for file in 0..<(3 + middle) {
                    try tmp.makeFile("top\(top)/mid\(middle)/file\(file).\(["bin", "jpg", "txt", "swift"][file % 4])", size: 1_000 * (top + 1) + file * 37)
                }
                try tmp.makeFile("top\(top)/mid\(middle)/deep/deeper/leaf.mov", size: 4_096 + middle)
            }
        }
        try tmp.makeFile("Tool.app/Contents/Resources/icon.png", size: 2_000)
        try tmp.makeFile("Tool.app/Contents/Info.plist", size: 100)
        try tmp.makeFile(".hidden/inner.bin", size: 3_000)
        try tmp.makeFile("skip/huge.bin", size: 90_000)
        try tmp.makeDirectory("empty")
        try FileManager.default.createSymbolicLink(at: tmp.path("top0/link"), withDestinationURL: tmp.path("top1"))

        let shared = try tmp.makeFile("top5/mid3/shared.bin", size: 200_000)
        try FileManager.default.linkItem(at: shared, to: tmp.path("top0/mid0/shared-link.bin"))
        try FileManager.default.linkItem(at: shared, to: tmp.path("top3/shared-link.bin"))
        return tmp
    }

    private func scan(_ tmp: TemporaryDirectory, workers: Int, options: ScanOptions? = nil) async throws -> ScanResult {
        var defaults = ScanOptions()
        defaults.excludedPaths = [tmp.path("skip").path]
        defaults.largeFileThreshold = 100_000
        let scanner = FileSystemScanner(workers: { _ in workers })
        return try await scanner.scan(root: tmp.url, options: options ?? defaults, progress: { _ in })
    }

    /// Every node's name, kind, flags, category and sizes, in tree order.
    private func outline(_ node: FileNode, path: String = "") -> [String] {
        let here = "\(path)/\(node.name) \(node.kind) \(node.flags.rawValue) \(node.category) \(node.logicalSize) \(node.allocatedSize) \(node.fileCount) \(node.directoryCount)"
        return [here] + node.children.flatMap { outline($0, path: path + "/" + node.name) }
    }

    @Test("Scanning with several workers gives exactly the one-at-a-time result", arguments: [2, 4, 8])
    func sameResultAsSequential(workers: Int) async throws {
        let tmp = try makeTree()
        let sequential = try await scan(tmp, workers: 1)

        for _ in 0..<3 {
            let parallel = try await scan(tmp, workers: workers)
            #expect(outline(parallel.root) == outline(sequential.root))
            #expect(parallel.statistics == sequential.statistics)
            #expect(parallel.totalIssueCount == sequential.totalIssueCount)
        }
        #expect(sequential.statistics.hardLinkDuplicateCount == 2)
        #expect(sequential.statistics.excludedItemCount == 1)
        #expect(sequential.statistics.directoryCount > 50)
    }

    @Test("The hard link whose path sorts first is the one counted, whichever worker reaches it first")
    func hardLinkCountedAtFirstPath() async throws {
        let tmp = try makeTree()
        for workers in [1, 8] {
            let result = try await scan(tmp, workers: workers)
            let counted = try #require(result.root.child(named: "top0")?.child(named: "mid0")?.child(named: "shared-link.bin"))
            let later = try #require(result.root.child(named: "top3")?.child(named: "shared-link.bin"))
            let original = try #require(result.root.child(named: "top5")?.child(named: "mid3")?.child(named: "shared.bin"))
            #expect(!counted.flags.contains(.hardLinkDuplicate))
            #expect(counted.allocatedSize > 0)
            #expect(later.flags.contains(.hardLinkDuplicate) && later.allocatedSize == 0)
            #expect(original.flags.contains(.hardLinkDuplicate) && original.allocatedSize == 0)
            #expect(result.statistics.largeFileCount == 1, "The 200 KB file counts as large once")
            let categoryTotal = result.statistics.categoryAllocatedBytes.values.reduce(0, +)
            #expect(categoryTotal == result.root.allocatedSize)
        }
    }

    @Test("A capped issue list keeps the same issues by path, however many workers ran")
    func cappedIssuesAreStable() async throws {
        let tmp = try TemporaryDirectory()
        var locked: [String] = []
        for index in 0..<12 {
            let directory = try tmp.makeDirectory("area\(index % 4)/locked\(index)")
            try tmp.makeFile("area\(index % 4)/ok\(index).bin", size: 10)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory.path)
            locked.append(directory.path)
        }
        defer {
            for path in locked {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            }
        }
        var options = ScanOptions()
        options.maxRecordedIssues = 5

        let sequential = try await scan(tmp, workers: 1, options: options)
        let parallel = try await scan(tmp, workers: 6, options: options)

        #expect(sequential.totalIssueCount == 12)
        #expect(parallel.totalIssueCount == 12)
        #expect(sequential.issues.map(\.path) == Array(locked.map { URL(filePath: $0).resolvingSymlinksInPath().path }.sorted().prefix(5)))
        #expect(parallel.issues.map(\.path) == sequential.issues.map(\.path))
    }

    @Test("Progress from several workers adds up to the final totals")
    func progressAddsUp() async throws {
        let tmp = try makeTree()
        let recorder = ProgressRecorder()
        let scanner = FileSystemScanner(workers: { _ in 8 })

        let result = try await scanner.scan(root: tmp.url, options: ScanOptions()) { recorder.append($0) }

        let events = recorder.events
        #expect(events.count >= 2)
        #expect(events.last?.filesVisited == result.statistics.fileCount)
        #expect(events.last?.directoriesVisited == result.statistics.directoryCount)
        let files = events.map(\.filesVisited)
        #expect(files == files.sorted(), "Counts never go backwards")
    }

    @Test("Stopping a parallel scan stops every worker")
    func cancellationStopsWorkers() async throws {
        let tmp = try TemporaryDirectory()
        for index in 0..<400 {
            try tmp.makeFile("dir\(index % 40)/sub\(index % 3)/file\(index).bin", size: 10)
        }
        let url = tmp.url
        let scanner = FileSystemScanner(workers: { _ in 8 })
        let task = Task {
            try await scanner.scan(root: url, options: ScanOptions()) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }

        // The scanner can be used again straight away: no worker was left holding a slot.
        let result = try await FileSystemScanner(workers: { _ in 8 }).scan(root: url, options: ScanOptions()) { _ in }
        #expect(result.statistics.fileCount == 400)
    }

    // MARK: - How many workers

    @Test("Workers depend on the storage and the number of processors")
    func workerCounts() {
        #expect(ScanParallelism.workers(for: .solidState, processorCount: 8) == 6)
        #expect(ScanParallelism.workers(for: .solidState, processorCount: 16) == 8)
        #expect(ScanParallelism.workers(for: .solidState, processorCount: 2) == 2)
        #expect(ScanParallelism.workers(for: .unknown, processorCount: 12) == 4)
        #expect(ScanParallelism.workers(for: .unknown, processorCount: 4) == 2)
        #expect(ScanParallelism.workers(for: .rotational, processorCount: 16) == 2)
        #expect(ScanParallelism.workers(for: .network, processorCount: 16) == 2)
    }

    @Test("This Mac's own disk isn't treated as a network volume")
    func localDiskIsLocal() throws {
        let tmp = try TemporaryDirectory()
        let medium = StorageMedium.of(tmp.url)
        #expect(medium != .network)
        #expect(ScanParallelism.workers(for: tmp.url) >= 2)
    }

    // MARK: - Benchmark

    /// Run with `TEST_RUNNER_MACCARE_BENCHMARK=1 xcodebuild test …`. Prints how long one worker
    /// and the default number take for a tree of 40,000 files.
    @Test("Benchmark: parallel against one worker", .enabled(if: ProcessInfo.processInfo.environment["MACCARE_BENCHMARK"] != nil))
    func benchmark() async throws {
        let tmp = try TemporaryDirectory()
        let empty = Data()
        for top in 0..<40 {
            for middle in 0..<20 {
                let folder = try tmp.makeDirectory("t\(top)/m\(middle)/inner")
                for file in 0..<50 {
                    try empty.write(to: folder.appending(path: "f\(file).dat"))
                }
            }
        }
        let clock = ContinuousClock()
        func time(_ workers: Int) async throws -> Duration {
            let scanner = FileSystemScanner(workers: { _ in workers })
            _ = try await scanner.scan(root: tmp.url, options: ScanOptions()) { _ in } // warm up
            var best = Duration.seconds(1_000)
            for _ in 0..<3 {
                let start = clock.now
                _ = try await scanner.scan(root: tmp.url, options: ScanOptions()) { _ in }
                best = min(best, clock.now - start)
            }
            return best
        }
        let defaultWorkers = ScanParallelism.workers(for: tmp.url)
        let one = try await time(1)
        let many = try await time(defaultWorkers)
        print("BENCHMARK 40,000 files: 1 worker \(one), \(defaultWorkers) workers \(many), \(String(format: "%.2f", one.timeInterval / many.timeInterval))× faster")
        #expect(many < one)
    }
}

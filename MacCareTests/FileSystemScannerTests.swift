import Foundation
import Testing
@testable import MacCare

@Suite("FileSystemScanner")
struct FileSystemScannerTests {
    private let scanner = FileSystemScanner()

    private func scan(_ directory: TemporaryDirectory, options: ScanOptions = ScanOptions()) async throws -> ScanResult {
        try await scanner.scan(root: directory.url, options: options, progress: { _ in })
    }

    // MARK: - Sizes and structure

    @Test("Sums logical sizes across nested folders")
    func sumsNestedSizes() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("a.bin", size: 10_000)
        try tmp.makeFile("nested/b.bin", size: 5_000)
        try tmp.makeFile("nested/deeper/c.bin", size: 1_234)
        try tmp.makeDirectory("empty")

        let result = try await scan(tmp)

        #expect(result.root.logicalSize == 16_234)
        #expect(result.root.fileCount == 3)
        #expect(result.root.directoryCount == 3)
        #expect(result.statistics.fileCount == 3)
        #expect(result.statistics.directoryCount == 3)
        #expect(result.root.child(named: "nested")?.logicalSize == 6_234)
        #expect(result.root.child(named: "nested")?.fileCount == 2)
        #expect(result.root.child(named: "empty")?.logicalSize == 0)
        #expect(result.isComplete)
    }

    @Test("Allocated size covers at least the logical size and matches the per-category totals")
    func allocatedSizes() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("one.bin", size: 4_097)
        try tmp.makeFile("two.bin", size: 100)

        let result = try await scan(tmp)

        #expect(result.root.allocatedSize >= result.root.logicalSize)
        let categoryTotal = result.statistics.categoryAllocatedBytes.values.reduce(0, +)
        #expect(categoryTotal == result.root.allocatedSize)
    }

    @Test("Children are sorted largest first")
    func childrenSortedBySize() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("small.bin", size: 1_000)
        try tmp.makeFile("large.bin", size: 900_000)
        try tmp.makeFile("medium.bin", size: 50_000)

        let result = try await scan(tmp)

        #expect(result.root.children.map(\.name) == ["large.bin", "medium.bin", "small.bin"])
    }

    // MARK: - Metadata

    @Test("Reads modification dates and categorizes by content type")
    func metadataExtraction() async throws {
        let tmp = try TemporaryDirectory()
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try tmp.makeFile("photo.jpg", size: 10, modified: date)
        try tmp.makeFile("archive.zip", size: 10)
        try tmp.makeFile("main.swift", size: 10)
        try tmp.makeFile("notes.txt", size: 10)
        try tmp.makeFile("mystery.unknownext", size: 10)

        let result = try await scan(tmp)
        let root = result.root

        let photo = try #require(root.child(named: "photo.jpg"))
        #expect(photo.kind == .file)
        #expect(photo.modificationDate.map { abs($0.timeIntervalSince(date)) < 1 } == true)
        #expect(photo.category == .images)
        #expect(root.child(named: "archive.zip")?.category == .archives)
        #expect(root.child(named: "main.swift")?.category == .developer)
        #expect(root.child(named: "notes.txt")?.category == .documents)
        #expect(root.child(named: "mystery.unknownext")?.category == .other)
    }

    @Test("Files inside an app bundle count as Applications")
    func packageContentsInheritCategory() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("Tool.app/Contents/Resources/icon.png", size: 2_000)
        try tmp.makeFile("Tool.app/Contents/Info.plist", size: 100)

        let result = try await scan(tmp)
        let app = try #require(result.root.child(named: "Tool.app"))

        #expect(app.kind == .package)
        #expect(app.category == .applications)
        #expect(result.statistics.categoryAllocatedBytes[.images, default: 0] == 0)
        #expect(result.statistics.categoryAllocatedBytes[.applications, default: 0] == app.allocatedSize)
    }

    @Test("Counts files at or above the large-file threshold")
    func largeFileThreshold() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("big.bin", size: 200_000)
        try tmp.makeFile("small.bin", size: 1_000)
        var options = ScanOptions()
        options.largeFileThreshold = 100_000

        let result = try await scan(tmp, options: options)

        #expect(result.statistics.largeFileCount == 1)
        #expect(result.statistics.largeFileBytes == result.root.child(named: "big.bin")?.allocatedSize)
    }

    // MARK: - Hidden files and exclusions

    @Test("Hidden files are included and flagged by default")
    func includesHiddenFiles() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile(".secret", size: 3_000)
        try tmp.makeFile("visible.txt", size: 1_000)

        let result = try await scan(tmp)

        #expect(result.root.fileCount == 2)
        #expect(result.root.child(named: ".secret")?.flags.contains(.hidden) == true)
        #expect(result.statistics.hiddenItemCount == 1)
    }

    @Test("Hidden files are skipped when excluded by options")
    func skipsHiddenFiles() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile(".secret", size: 3_000)
        try tmp.makeFile(".hiddenDir/inner.bin", size: 3_000)
        try tmp.makeFile("visible.txt", size: 1_000)
        var options = ScanOptions()
        options.includeHiddenFiles = false

        let result = try await scan(tmp, options: options)

        #expect(result.root.children.map(\.name) == ["visible.txt"])
        #expect(result.root.logicalSize == 1_000)
    }

    @Test("Excluded paths are neither descended into nor counted")
    func excludedPaths() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("keep/a.bin", size: 1_000)
        try tmp.makeFile("skip/b.bin", size: 50_000)
        var options = ScanOptions()
        options.excludedPaths = [tmp.path("skip").path]

        let result = try await scan(tmp, options: options)

        #expect(result.root.child(named: "skip") == nil)
        #expect(result.root.logicalSize == 1_000)
        #expect(result.statistics.excludedItemCount == 1)
    }

    // MARK: - Links

    @Test("Symbolic links are recorded but never followed")
    func symlinksNotFollowed() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("real/big.bin", size: 100_000)
        try FileManager.default.createSymbolicLink(at: tmp.path("link"), withDestinationURL: tmp.path("real"))

        let result = try await scan(tmp)
        let link = try #require(result.root.child(named: "link"))

        #expect(link.kind == .symlink)
        #expect(link.children.isEmpty)
        #expect(link.logicalSize < 1_000)
        #expect(result.root.logicalSize < 101_000)
        #expect(result.statistics.symlinkCount == 1)
    }

    @Test("A symlink pointing at its own ancestor doesn't cause an endless scan")
    func symlinkCycle() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("a/b/file.bin", size: 10)
        try FileManager.default.createSymbolicLink(at: tmp.path("a/b/loop"), withDestinationURL: tmp.url)

        let result = try await scan(tmp)

        #expect(result.statistics.symlinkCount == 1)
        #expect(result.statistics.fileCount == 2)
    }

    @Test("Hard links are counted once in allocated size")
    func hardLinksCountedOnce() async throws {
        let tmp = try TemporaryDirectory()
        let original = try tmp.makeFile("original.bin", size: 200_000)
        try FileManager.default.linkItem(at: original, to: tmp.path("hardlink.bin"))

        let result = try await scan(tmp)
        let single = try #require(result.root.children.first { !$0.flags.contains(.hardLinkDuplicate) })
        let duplicate = try #require(result.root.children.first { $0.flags.contains(.hardLinkDuplicate) })

        #expect(duplicate.allocatedSize == 0)
        #expect(duplicate.logicalSize == 200_000)
        #expect(result.root.allocatedSize == single.allocatedSize)
        #expect(result.statistics.hardLinkDuplicateCount == 1)
    }

    // MARK: - Failures

    @Test("An unreadable folder is reported and the rest of the scan continues")
    func permissionDenied() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("readable/ok.bin", size: 1_000)
        try tmp.makeFile("locked/hidden-from-us.bin", size: 9_000)
        let locked = tmp.path("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let result = try await scan(tmp)

        #expect(result.root.logicalSize == 1_000)
        #expect(result.root.child(named: "locked")?.flags.contains(.unreadable) == true)
        #expect(result.totalIssueCount == 1)
        #expect(result.issues.first?.kind == .permissionDenied)
        #expect(result.issues.first?.path.hasSuffix("/locked") == true)
        #expect(!result.isComplete)
    }

    @Test("Recorded issues are capped while the total stays accurate")
    func issueCap() async throws {
        let tmp = try TemporaryDirectory()
        var lockedPaths: [String] = []
        for index in 0..<3 {
            let directory = try tmp.makeDirectory("locked\(index)")
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory.path)
            lockedPaths.append(directory.path)
        }
        defer {
            for path in lockedPaths {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            }
        }
        var options = ScanOptions()
        options.maxRecordedIssues = 2

        let result = try await scan(tmp, options: options)

        #expect(result.issues.count == 2)
        #expect(result.totalIssueCount == 3)
    }

    @Test("Scanning a file instead of a folder fails clearly")
    func rootMustBeDirectory() async throws {
        let tmp = try TemporaryDirectory()
        let file = try tmp.makeFile("file.bin", size: 10)

        await #expect(throws: MacCareError.self) {
            try await scanner.scan(root: file, options: ScanOptions(), progress: { _ in })
        }
    }

    @Test("Scanning a missing folder fails clearly")
    func missingRoot() async throws {
        let tmp = try TemporaryDirectory()

        await #expect(throws: MacCareError.self) {
            try await scanner.scan(root: tmp.path("does-not-exist"), options: ScanOptions(), progress: { _ in })
        }
    }

    @Test("Maximum depth stops descent and records an issue")
    func depthLimit() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("1/2/3/deep.bin", size: 500)
        var options = ScanOptions()
        options.maxDepth = 2

        let result = try await scan(tmp, options: options)

        #expect(result.issues.contains { $0.kind == .depthLimitReached })
        #expect(result.root.logicalSize == 0)
    }

    // MARK: - Progress and cancellation

    @Test("Reports progress, ending with the final totals")
    func reportsProgress() async throws {
        let tmp = try TemporaryDirectory()
        for index in 0..<50 {
            try tmp.makeFile("dir\(index % 5)/file\(index).bin", size: 100)
        }
        let recorder = ProgressRecorder()

        let result = try await scanner.scan(root: tmp.url, options: ScanOptions()) { recorder.append($0) }

        let events = recorder.events
        #expect(!events.isEmpty)
        #expect(events.last?.filesVisited == result.statistics.fileCount)
        #expect(events.last?.directoriesVisited == result.statistics.directoryCount)
    }

    @Test("Cancelling mid-scan throws CancellationError")
    func cancellation() async throws {
        let tmp = try TemporaryDirectory()
        for index in 0..<200 {
            try tmp.makeFile("dir\(index % 20)/file\(index).bin", size: 10)
        }

        let scanner = scanner
        let url = tmp.url
        let recorder = ProgressRecorder()

        // Run in a separate task: cancelling the test's own task would make Swift Testing skip the test.
        let task = Task {
            try await scanner.scan(root: url, options: ScanOptions()) { progress in
                recorder.append(progress)
                // The callback runs synchronously inside the scanning task. Cancel that task on the first update.
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        // The scan stopped right after the first update instead of finishing the whole tree.
        #expect(recorder.events.count == 1)
        #expect((recorder.events.first?.filesVisited ?? .max) < 200)
    }

    @Test("A task cancelled before scanning starts doesn't scan")
    func cancelledBeforeStart() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("file.bin", size: 10)
        let scanner = scanner
        let url = tmp.url

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await scanner.scan(root: url, options: ScanOptions(), progress: { _ in })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

/// Thread-safe collector for progress callbacks.
final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ScanProgress] = []

    func append(_ progress: ScanProgress) {
        lock.withLock { storage.append(progress) }
    }

    var events: [ScanProgress] {
        lock.withLock { storage }
    }
}

// MARK: - Cloud-only folders

@Suite("Cloud-only folders")
struct CloudOnlyScanTests {
    @Test("A folder stored only in the cloud is recorded without being opened")
    func cloudOnlyFoldersArentOpened() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("Mobile Documents/Books/Book.epub/OEBPS/chapter.xhtml", size: 50_000)
        try tmp.makeFile("Mobile Documents/Books/Notes.txt", size: 2_000)
        try tmp.makeFile("Documents/Report.pdf", size: 8_000)

        // macOS marks cloud-only folders itself, so the test says which one is.
        let scanner = FileSystemScanner(isCloudOnly: { $0.lastPathComponent == "Book.epub" })
        let result = try await scanner.scan(root: tmp.url, options: ScanOptions()) { _ in }

        let book = try #require(result.root.child(named: "Mobile Documents")?.child(named: "Books")?.child(named: "Book.epub"))
        #expect(book.flags.contains(.cloudOnly))
        #expect(book.children.isEmpty, "Its contents weren't listed, so nothing was downloaded")
        #expect(book.allocatedSize == 0, "It takes no space on this Mac")
        #expect(book.kind == .package, "An .epub is a package")
        #expect(book.category == .documents)
        #expect(result.statistics.cloudOnlyFolderCount == 1)
        #expect(result.statistics.fileCount == 2, "The two local files are counted, the book's contents aren't")
        #expect(result.root.child(named: "Documents")?.child(named: "Report.pdf") != nil)
    }

    @Test("An ordinary folder isn't cloud-only")
    func ordinaryFoldersArentCloudOnly() throws {
        let tmp = try TemporaryDirectory()
        let folder = try tmp.makeDirectory("Local")
        #expect(!FileSystemScanner.isDataless(folder))
        #expect(!FileSystemScanner.isDataless(tmp.path("Missing")), "A missing path isn't cloud-only")
    }

    @Test("Scan statistics saved before cloud-only folders were counted still load")
    func olderStatisticsStillDecode() throws {
        let json = #"{"fileCount":3,"directoryCount":1,"symlinkCount":0,"hiddenItemCount":0,"hardLinkDuplicateCount":0,"excludedItemCount":0,"skippedVolumeCount":0,"largeFileCount":0,"largeFileBytes":0,"categoryAllocatedBytes":[]}"#
        let statistics = try JSONDecoder().decode(ScanStatistics.self, from: Data(json.utf8))
        #expect(statistics.fileCount == 3)
        #expect(statistics.cloudOnlyFolderCount == 0)

        var counted = ScanStatistics()
        counted.cloudOnlyFolderCount = 4
        counted.categoryAllocatedBytes = [.images: 10]
        let decoded = try JSONDecoder().decode(ScanStatistics.self, from: JSONEncoder().encode(counted))
        #expect(decoded == counted)
    }
}

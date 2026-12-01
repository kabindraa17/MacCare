import Foundation
import Testing
@testable import MacCare

@Suite("FileSystemBrowser and FolderSizeCalculator")
struct BrowserServiceTests {
    @Test("Lists files, folders, packages and symlinks with the right kinds")
    func listsKinds() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("doc.txt", size: 1_234)
        try tmp.makeDirectory("Folder")
        try tmp.makeFile("Tool.app/Contents/Info.plist", size: 10)
        try FileManager.default.createSymbolicLink(at: tmp.path("link"), withDestinationURL: tmp.path("Folder"))
        try tmp.makeFile(".hidden", size: 5)

        let visible = try await FileSystemBrowser().list(tmp.url, includeHidden: false)
        let byName = Dictionary(uniqueKeysWithValues: visible.items.map { ($0.name, $0) })

        #expect(Set(byName.keys) == ["doc.txt", "Folder", "Tool.app", "link"])
        #expect(byName["doc.txt"]?.kind == .file)
        #expect(byName["doc.txt"]?.logicalSize == 1_234)
        #expect(byName["Folder"]?.kind == .directory)
        #expect(byName["Folder"]?.allocatedSize == nil)
        #expect(byName["Tool.app"]?.kind == .package)
        #expect(byName["link"]?.kind == .symlink)
        #expect(byName["doc.txt"]?.fileIdentifier != nil)

        let all = try await FileSystemBrowser().list(tmp.url, includeHidden: true)
        #expect(all.items.contains { $0.name == ".hidden" && $0.isHidden })
    }

    @Test("Listing a missing folder throws")
    func missingFolder() async throws {
        let tmp = try TemporaryDirectory()
        await #expect(throws: (any Error).self) {
            try await FileSystemBrowser().list(tmp.path("nope"), includeHidden: false)
        }
    }

    @Test("Folder size sums nested files, counts hard links once, and ignores symlink targets")
    func folderSize() async throws {
        let tmp = try TemporaryDirectory()
        let file = try tmp.makeFile("f/a.bin", size: 10_000)
        try tmp.makeFile("f/sub/b.bin", size: 5_000)
        try FileManager.default.linkItem(at: file, to: tmp.path("f/hardlink.bin"))
        try tmp.makeFile("elsewhere/big.bin", size: 500_000)
        try FileManager.default.createSymbolicLink(at: tmp.path("f/link"), withDestinationURL: tmp.path("elsewhere"))

        let size = try await FolderSizeCalculator().size(of: tmp.path("f"))

        #expect(size.logicalSize < 100_000)
        #expect(size.fileCount == 4) // a, b, hardlink, symlink
        let single = try await FolderSizeCalculator().size(of: tmp.path("f/sub"))
        #expect(single.logicalSize == 5_000)
        #expect(size.isComplete)
    }

    @Test("Folder sizing stops when cancelled")
    func folderSizeCancellation() async throws {
        let tmp = try TemporaryDirectory()
        for index in 0..<100 { try tmp.makeFile("f/\(index).bin", size: 10) }
        let sizer = FolderSizeCalculator()
        let url = tmp.path("f")

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await sizer.size(of: url)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Suite("FileMetadataService")
struct FileMetadataServiceTests {
    @Test("Reads general metadata, permissions and extended attributes")
    func metadata() throws {
        let tmp = try TemporaryDirectory()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let file = try tmp.makeFile("download.zip", size: 4_096, modified: date)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let sources = try PropertyListSerialization.data(fromPropertyList: ["https://example.com/download.zip", ""], format: .binary, options: 0)
        try setAttribute("com.apple.metadata:kMDItemWhereFroms", sources, on: file)
        try setAttribute("com.example.test", Data("x".utf8), on: file)

        let metadata = try FileMetadataService().metadata(for: file)

        #expect(metadata.kind == .file)
        #expect(metadata.logicalSize == 4_096)
        #expect(metadata.modificationDate.map { abs($0.timeIntervalSince(date)) < 1 } == true)
        #expect(metadata.permissionsString == "rw-r-----")
        #expect(metadata.contentTypeIdentifier == "public.zip-archive")
        #expect(metadata.extendedAttributeNames.contains("com.example.test"))
        #expect(metadata.whereFroms == ["https://example.com/download.zip"])
        #expect(metadata.hardLinkCount == 1)
    }

    @Test("Reports a symlink itself and where it points")
    func symlink() throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("target.txt", size: 10)
        let link = tmp.path("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "target.txt")

        let metadata = try FileMetadataService().metadata(for: link)

        #expect(metadata.kind == .symlink)
        #expect(metadata.symlinkDestination == "target.txt")
    }

    private func setAttribute(_ name: String, _ data: Data, on url: URL) throws {
        let result = data.withUnsafeBytes { bytes in
            setxattr(url.path, name, bytes.baseAddress, data.count, 0, 0)
        }
        if result != 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}

@Suite("FileBrowserViewModel")
@MainActor
struct FileBrowserViewModelTests {
    private func makeModel(root: URL) -> FileBrowserViewModel {
        FileBrowserViewModel(access: FixedLocationAccess(root: root), lister: FileSystemBrowser(), sizer: FolderSizeCalculator())
    }

    private func location(_ url: URL) -> ScanLocation {
        ScanLocation(id: UUID(), displayName: url.lastPathComponent, path: url.path, bookmarkData: Data(), addedAt: Date())
    }

    @Test("Opens a location, navigates within it, and never above it")
    func navigation() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("a.txt", size: 10)
        try tmp.makeFile("Sub/b.txt", size: 2_000)
        let model = makeModel(root: tmp.url)
        let loc = location(tmp.url)
        model.selectedLocationID = loc.id

        await model.open(loc)
        await model.waitForIdle()
        #expect(model.state == .loaded)
        #expect(Set(model.items.map(\.name)) == ["a.txt", "Sub"])
        #expect(!model.canNavigateUp)

        // Folder sizes are measured in the background.
        guard case .measured(let size)? = model.folderSizes[tmp.path("Sub").path] else {
            Issue.record("Folder size wasn't measured")
            return
        }
        #expect(size.logicalSize == 2_000)

        model.navigate(to: tmp.path("Sub"))
        await model.waitForIdle()
        #expect(model.items.map(\.name) == ["b.txt"])
        #expect(model.breadcrumbs.map(\.name) == [tmp.url.lastPathComponent, "Sub"])
        #expect(model.canNavigateUp)

        model.navigate(to: tmp.url.deletingLastPathComponent())
        #expect(model.currentURL?.lastPathComponent == "Sub", "Navigating outside the location is refused")

        model.navigateUp()
        await model.waitForIdle()
        #expect(model.currentURL?.standardizedFileURL.path == tmp.url.standardizedFileURL.path)
    }

    @Test("Search and filters narrow the rows; removed items disappear")
    func filtering() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("Report.pdf", size: 10)
        try tmp.makeFile("photo.jpg", size: 10)
        try tmp.makeDirectory("Reports")
        let model = makeModel(root: tmp.url)
        let loc = location(tmp.url)
        model.selectedLocationID = loc.id
        await model.open(loc)
        await model.waitForIdle()

        model.searchText = "report"
        #expect(Set(model.rows.map(\.name)) == ["Report.pdf", "Reports"])

        model.kindFilter = .files
        #expect(model.rows.map(\.name) == ["Report.pdf"])

        model.searchText = ""
        model.kindFilter = .all
        model.categoryFilter = .images
        #expect(model.rows.map(\.name) == ["photo.jpg"])

        model.categoryFilter = nil
        model.itemsWereRemoved([tmp.path("photo.jpg").path])
        #expect(!model.rows.contains { $0.name == "photo.jpg" })
    }
}

@Suite("LocationAccessRegistry")
struct LocationAccessRegistryTests {
    private actor CountingRepository: ScanLocationRepository {
        let url: URL
        private(set) var accessCount = 0
        init(url: URL) { self.url = url }

        func loadLocations() -> [ScanLocation] { [] }
        func addLocation(for url: URL) -> ScanLocation { fatalError("unused") }
        func removeLocation(id: UUID) {}
        func beginAccess(to location: ScanLocation) -> SecurityScopedAccess {
            accessCount += 1
            return SecurityScopedAccess(url: url)
        }
    }

    @Test("Opens access once per location and reopens after revoking")
    func reuse() async throws {
        let tmp = try TemporaryDirectory()
        let repository = CountingRepository(url: tmp.url)
        let registry = LocationAccessRegistry(repository: repository)
        let location = ScanLocation(id: UUID(), displayName: "t", path: tmp.url.path, bookmarkData: Data(), addedAt: Date())

        _ = try await registry.rootURL(for: location)
        _ = try await registry.rootURL(for: location)
        #expect(await repository.accessCount == 1)
        #expect(await registry.activeRoots() == [tmp.url])

        await registry.revokeAccess(to: location.id)
        #expect(await registry.activeRoots().isEmpty)
        _ = try await registry.rootURL(for: location)
        #expect(await repository.accessCount == 2)
    }
}

@Suite("Scan result updates after cleanup")
struct ScanRemovalTests {
    @Test("Removing items gives the same totals as rescanning after deleting them")
    func matchesRescan() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("keep/a.jpg", size: 10_000)
        try tmp.makeFile("keep/remove-me.zip", size: 300_000)
        try tmp.makeFile("gone/x.txt", size: 5_000)
        try tmp.makeFile("gone/deep/y.mov", size: 20_000)
        try tmp.makeFile("top.bin", size: 1_000)
        var options = ScanOptions()
        options.largeFileThreshold = 100_000
        let scanner = FileSystemScanner()

        let before = try await scanner.scan(root: tmp.url, options: options, progress: { _ in })
        let removed = [
            before.rootURL.appending(path: "keep/remove-me.zip").path,
            before.rootURL.appending(path: "gone").path,
            before.rootURL.appending(path: "gone/deep/y.mov").path, // Inside a removed folder; must not double-count.
        ]
        let updated = before.removing(paths: removed)

        try FileManager.default.removeItem(at: tmp.path("keep/remove-me.zip"))
        try FileManager.default.removeItem(at: tmp.path("gone"))
        let rescanned = try await scanner.scan(root: tmp.url, options: options, progress: { _ in })

        #expect(updated.id == before.id)
        #expect(updated.root.allocatedSize == rescanned.root.allocatedSize)
        #expect(updated.root.logicalSize == rescanned.root.logicalSize)
        #expect(updated.statistics.fileCount == rescanned.statistics.fileCount)
        #expect(updated.statistics.directoryCount == rescanned.statistics.directoryCount)
        #expect(updated.statistics.largeFileCount == rescanned.statistics.largeFileCount)
        #expect(updated.statistics.largeFileBytes == rescanned.statistics.largeFileBytes)
        #expect(updated.statistics.categoryAllocatedBytes.filter { $0.value != 0 } == rescanned.statistics.categoryAllocatedBytes.filter { $0.value != 0 })
        #expect(updated.root.child(named: "gone") == nil)
    }

    @Test("Paths outside the scan root leave the result untouched")
    func ignoresOutsidePaths() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("a.bin", size: 10)
        let result = try await FileSystemScanner().scan(root: tmp.url, options: ScanOptions(), progress: { _ in })
        #expect(result.removing(paths: ["/somewhere/else"]).root === result.root)
    }

    @Test("Dashboard cleanup activity counts only items trashed in the last 30 days")
    @MainActor
    func cleanupActivity() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        func record(daysAgo: Double, status: CleanupItemResult.Status, size: Int64) -> CleanupRecord {
            let selected = SelectedItem(
                identity: FileIdentity(path: "/x/\(daysAgo)", kind: .file, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
                name: "f", category: .other, allocatedSize: size, isSizeKnown: true, isHidden: false
            )
            return CleanupRecord(result: CleanupItemResult(item: selected, status: status), source: .fileBrowser,
                                 date: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let records = [
            record(daysAgo: 1, status: .trashed(nil), size: 100),
            record(daysAgo: 10, status: .trashed(nil), size: 50),
            record(daysAgo: 40, status: .trashed(nil), size: 999),
            record(daysAgo: 2, status: .skipped("changed"), size: 777),
        ]

        let activity = DashboardViewModel.activity(from: records, now: now)

        #expect(activity.itemCount == 2)
        #expect(activity.bytes == 150)
        #expect(activity.lastDate == now.addingTimeInterval(-86_400))
    }
}

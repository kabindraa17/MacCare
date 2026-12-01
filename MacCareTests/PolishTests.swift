import Foundation
import Observation
import Testing
@testable import MacCare

// MARK: - Fakes

/// Keeps scan locations in memory.
private actor InMemoryLocationRepository: ScanLocationRepository {
    private(set) var locations: [ScanLocation]

    init(_ locations: [ScanLocation]) { self.locations = locations }

    func loadLocations() -> [ScanLocation] { locations }

    func addLocation(for url: URL) -> ScanLocation {
        if let existing = locations.first(where: { $0.path == url.path }) { return existing }
        let location = ScanLocation(id: UUID(), displayName: url.lastPathComponent, path: url.path, bookmarkData: Data(), addedAt: Date())
        locations.append(location)
        return location
    }

    func removeLocation(id: UUID) { locations.removeAll { $0.id == id } }

    func beginAccess(to location: ScanLocation) throws -> SecurityScopedAccess {
        throw MacCareError.bookmarkResolutionFailed(name: location.displayName, reason: "Not used in tests.")
    }
}

/// Opens locations by path, failing for the paths it's told to.
private actor PathLocationAccess: LocationAccessProviding {
    private var failing: Set<String>
    private var active: [UUID: URL] = [:]

    init(failing: Set<String> = []) { self.failing = failing }

    func rootURL(for location: ScanLocation) throws -> URL {
        if failing.contains(location.path) {
            throw MacCareError.bookmarkResolutionFailed(name: location.displayName, reason: "Simulated.")
        }
        let url = URL(filePath: location.path, directoryHint: .isDirectory)
        active[location.id] = url
        return url
    }

    func activeRoots() -> [URL] { Array(active.values) }
    func revokeAccess(to locationID: UUID) { active.removeValue(forKey: locationID) }
}

/// Returns preset folders instead of showing a panel.
@MainActor
private final class FakeFolderPicker: FolderPicking {
    var result: [URL]
    private(set) var startedAt: URL?

    init(_ result: [URL] = []) { self.result = result }

    func pickFolders(prompt: String, message: String, startingAt directory: URL?) async -> [URL] {
        startedAt = directory
        return result
    }
}

private func location(_ url: URL, name: String? = nil) -> ScanLocation {
    ScanLocation(id: UUID(), displayName: name ?? url.lastPathComponent, path: url.path, bookmarkData: Data(), addedAt: Date())
}

private func item(_ path: String, size: Int64, kind: FileNode.Kind = .file) -> SelectedItem {
    SelectedItem(
        identity: FileIdentity(path: path, kind: kind, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
        name: (path as NSString).lastPathComponent, category: .other, allocatedSize: size, isSizeKnown: true, isHidden: false
    )
}

// MARK: - Performance

@Suite("Selection performance")
@MainActor
struct SelectionPerformanceTests {
    @Test("Checking thousands of items one at a time stays fast, and totals stay right")
    func manySingleChecks() {
        let selection = FileSelectionModel()
        let items = (0..<20_000).map { item("/root/folder\($0 % 50)/file\($0)", size: 10) }

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            // This is what a group's “select all” checkbox does: one binding at a time.
            for entry in items { selection.setSelected(entry, true) }
            _ = selection.totalBytes
        }
        #expect(selection.count == 20_000)
        #expect(selection.totalBytes == 200_000)
        #expect(elapsed < .seconds(3), "Took \(elapsed)")
    }

    @Test("Totals count items inside a checked folder once, and follow changes")
    func totalsFollowChanges() {
        let selection = FileSelectionModel()
        selection.select([item("/a/one", size: 100), item("/a/two", size: 50)])
        #expect(selection.totalBytes == 150)

        selection.setSelected(item("/a", size: 1_000, kind: .directory), true)
        #expect(selection.totalBytes == 1_000)

        selection.select([SelectedItem(
            identity: FileIdentity(path: "/b", kind: .directory, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
            name: "b", category: .other, allocatedSize: 0, isSizeKnown: false, isHidden: false
        )])
        #expect(selection.hasUnmeasuredItems)

        selection.deselect(paths: ["/b", "/never-checked"])
        #expect(!selection.hasUnmeasuredItems)
        selection.clear()
        #expect(selection.totalBytes == 0)
    }

    @Test("Views reading the total are told when the selection changes")
    func observation() {
        let selection = FileSelectionModel()
        _ = selection.totalBytes
        let changed = Flag()
        withObservationTracking {
            _ = selection.totalBytes
        } onChange: {
            changed.set()
        }
        selection.setSelected(item("/x", size: 1), true)
        #expect(changed.isSet)
    }
}

// MARK: - Error handling

@Suite("Error handling")
@MainActor
struct ErrorHandlingTests {
    @Test("Errors wait their turn, repeats are shown once, and a burst is capped")
    func errorQueue() {
        let errors = ErrorCenter()
        errors.present(title: "First", message: "a")
        errors.present(title: "Second", message: "b")
        errors.present(title: "First", message: "a")
        #expect(errors.current?.title == "First")
        #expect(errors.pending.count == 2)

        errors.dismissCurrent()
        #expect(errors.current?.title == "Second")
        errors.dismissCurrent()
        #expect(errors.current == nil)
        errors.dismissCurrent()

        for index in 0..<20 { errors.present(title: "E\(index)", message: "") }
        #expect(errors.pending.count == ErrorCenter.maxPending)
        #expect(errors.current?.title == "E0", "The earliest error shows first")
    }

    @Test("A full disk is recognized, however the error is wrapped", arguments: [
        (CocoaError(.fileWriteOutOfSpace) as any Error, true),
        (NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) as any Error, true),
        (NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
        ]) as any Error, true),
        (CocoaError(.fileWriteNoPermission) as any Error, false),
    ])
    func outOfSpace(error: any Error, expected: Bool) {
        #expect(JSONFileStore<[String]>.isOutOfSpace(error) == expected)
    }

    @Test("Folders that are missing or in the Trash are reported, and usable ones aren't")
    func locationProblems() throws {
        let tmp = try TemporaryDirectory()
        let folder = try tmp.makeDirectory("Projects")
        let trashed = try tmp.makeDirectory(".Trash/Old Projects")
        #expect(ScanLocationsModel.problem(with: folder, name: "Projects") == nil)
        #expect(ScanLocationsModel.problem(with: trashed, name: "Old Projects")?.contains("in the Trash") == true)
        #expect(ScanLocationsModel.problem(with: tmp.path("Gone"), name: "Gone")?.contains("can't be found") == true)
    }

    @Test("Opening every location notes the ones that fail and leaves them out of the granted folders")
    func unavailableLocations() async throws {
        let tmp = try TemporaryDirectory()
        let good = location(try tmp.makeDirectory("Good"))
        let broken = location(tmp.path("Broken"))
        let missing = location(tmp.path("Missing"))
        let trashed = location(try tmp.makeDirectory(".Trash/Trashed"))
        let repository = InMemoryLocationRepository([good, broken, missing, trashed])
        let model = ScanLocationsModel(
            repository: repository,
            access: PathLocationAccess(failing: [broken.path]),
            picker: FakeFolderPicker(),
            errors: ErrorCenter()
        )
        await model.load()

        let roots = await model.openAllAccess()
        #expect(roots.map(\.path) == [good.path])
        #expect(Set(model.unavailable.keys) == [broken.id, missing.id, trashed.id])
        #expect(model.unavailable[broken.id]?.contains("couldn't find") == true)
        #expect(model.unavailable[good.id] == nil)
    }

    @Test("Locating a folder again replaces the broken location, and cancelling changes nothing")
    func locateAgain() async throws {
        let tmp = try TemporaryDirectory()
        let moved = try tmp.makeDirectory("Moved")
        let broken = location(tmp.path("Original/Projects"), name: "Projects")
        let repository = InMemoryLocationRepository([broken])
        let picker = FakeFolderPicker()
        let model = ScanLocationsModel(repository: repository, access: PathLocationAccess(), picker: picker, errors: ErrorCenter())
        await model.load()
        _ = await model.openAllAccess()
        #expect(model.unavailable[broken.id] != nil)

        #expect(await model.locateAgain(broken) == nil)
        #expect(picker.startedAt?.lastPathComponent == "Original", "The panel opens where the folder used to be")
        #expect(await repository.locations.map(\.id) == [broken.id], "Cancelling keeps the location")

        picker.result = [moved]
        let replacement = try #require(await model.locateAgain(broken))
        #expect(await repository.locations.map(\.id) == [replacement.id])
        #expect(model.locations.map(\.path) == [moved.path])
        #expect(model.unavailable.isEmpty)
    }
}

// MARK: - Announcements

@Suite("VoiceOver announcements")
@MainActor
struct AnnouncementTests {
    @Test("A finished scan is announced with its size")
    func scanAnnouncement() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("a.bin", size: 2_000)
        let useCase = ScanLocationUseCase(
            scanner: FileSystemScanner(),
            access: FixedLocationAccess(root: tmp.url),
            summaries: NoSummaries()
        )
        let model = ScanSessionModel(useCase: useCase, summaries: NoSummaries(), errors: ErrorCenter())
        var spoken: [String] = []
        model.announce = { spoken.append($0) }
        model.start(location(tmp.url, name: "Scratch"))
        await model.waitForCurrentScan()
        #expect(spoken.count == 1)
        #expect(spoken.first?.hasPrefix("Scan of Scratch finished. 1 file, ") == true)
    }

    @Test("Cleanup results are summarized, including items that weren't moved")
    func cleanupAnnouncement() {
        let moved = CleanupItemResult(item: item("/a", size: 1_000_000), status: .trashed(nil))
        let skipped = CleanupItemResult(item: item("/b", size: 5), status: .skipped("changed"))
        let report = CleanupReport(results: [moved, skipped], source: .fileBrowser, historyWarning: nil)
        #expect(FileOperationsModel.announcement(for: report) == "Moved 1 item to the Trash, 1 MB. 1 item wasn't moved.")
        let empty = CleanupReport(results: [skipped], source: .fileBrowser, historyWarning: nil)
        #expect(FileOperationsModel.announcement(for: empty).hasPrefix("Nothing was moved"))
    }

    @Test("The history summary counts items it couldn't check")
    func uncheckedCount() {
        let records = [
            CleanupRecord(result: CleanupItemResult(item: item("/a", size: 1), status: .trashed(nil)), source: .fileBrowser, date: Date()),
            CleanupRecord(result: CleanupItemResult(item: item("/b", size: 1), status: .trashed(nil)), source: .fileBrowser, date: Date()),
            CleanupRecord(result: CleanupItemResult(item: item("/c", size: 1), status: .skipped("x")), source: .fileBrowser, date: Date()),
        ]
        let summary = CleanupHistorySummary(records: records, states: [records[0].id: .inTrash, records[1].id: .unknown])
        #expect(summary.uncheckedCount == 1)
        #expect(summary.inTrashCount == 1)
    }
}

/// A thread-safe flag for change callbacks.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private actor NoSummaries: ScanSummaryRepository {
    func loadRecent() -> [ScanSummary] { [] }
    func save(_ summary: ScanSummary) {}
}

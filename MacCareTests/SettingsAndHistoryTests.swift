import Foundation
import Testing
@testable import MacCare

/// A scratch folder with its path spelled the way the scanner and policy see it (`/private/var/…`).
private func resolvedRoot(_ tmp: TemporaryDirectory) -> URL {
    tmp.url.resolvingSymlinksInPath()
}

private func makeEngine(
    _ tmp: TemporaryDirectory,
    root: URL,
    history: any CleanupHistoryRepository,
    protected: [String] = []
) -> SafeCleanupEngine {
    var preferences = UserPreferences()
    preferences.protectedFolders = protected
    return SafeCleanupEngine(
        trash: FakeTrash(trashDirectory: root.appending(path: ".Trash")),
        policy: PathSafetyPolicy(homeDirectory: root.appending(path: "home"), protectedPrefixes: []),
        history: history,
        access: FixedLocationAccess(root: root),
        protectedFolders: InMemoryPreferencesRepository(preferences)
    )
}

private func plan(_ urls: [URL], source: CleanupSource = .fileBrowser) throws -> CleanupPlan {
    CleanupPlan(selection: try urls.map(selectedItem(at:)), source: source)
}

@Suite("Preferences")
struct PreferencesTests {
    @Test("Settings decode leniently: missing or unknown values fall back to defaults")
    func lenientDecoding() throws {
        let json = #"{"appearance": "sepia", "largeFileSize": 50000000, "protectedFolders": ["/Users/a/Keep"]}"#
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: Data(json.utf8))
        #expect(decoded.appearance == .system)
        #expect(decoded.largeFileSize == 50_000_000)
        #expect(decoded.protectedFolders == ["/Users/a/Keep"])
        #expect(decoded.includeHiddenFiles)
        #expect(decoded.historyRetention == .forever)

        let empty = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        #expect(empty == UserPreferences())
    }

    @Test("Settings turn into scan options and Large & Old Files filters")
    func derivedValues() {
        var preferences = UserPreferences()
        preferences.includeHiddenFiles = false
        preferences.excludedFolders = ["/Users/a/VMs"]
        preferences.largeFileSize = 250_000_000
        preferences.oldFileDays = 365

        let options = preferences.scanOptions
        #expect(!options.includeHiddenFiles)
        #expect(options.excludedPaths == ["/Users/a/VMs"])
        #expect(options.largeFileThreshold == 250_000_000)

        let criteria = preferences.largeOldFilesDefaults
        #expect(criteria.minimumSize == 250_000_000)
        #expect(criteria.notModifiedForDays == 365)
        #expect(LargeOldFilesCriteria.sizeChoices.contains(preferences.largeFileSize))
        #expect(UserPreferences.oldFileDayChoices.allSatisfy { LargeOldFilesCriteria.ageChoices.contains($0) })
    }

    @Test("Folder lists skip duplicates and folders already covered, and absorb nested entries")
    func folderList() {
        var list: [String] = []
        #expect(FolderList.add("/Users/a/Projects/app", to: &list))
        #expect(FolderList.add("/Users/a/Music", to: &list))
        #expect(!FolderList.add("/Users/a/Music", to: &list))
        #expect(!FolderList.add("/Users/a/Music/Library", to: &list))
        #expect(FolderList.add("/Users/a/Projects", to: &list))
        #expect(list == ["/Users/a/Music", "/Users/a/Projects"])
    }

    @Test("History retention cutoffs")
    func retention() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        #expect(HistoryRetention.forever.cutoff(now: now) == nil)
        #expect(HistoryRetention.thirtyDays.cutoff(now: now) == now.addingTimeInterval(-30 * 86_400))
    }

    @Test("The preferences file round-trips, and protected folders come from it")
    func repository() async throws {
        let tmp = try TemporaryDirectory()
        let url = tmp.path("preferences.json")
        let repository = FilePreferencesRepository(storeURL: url)
        #expect(try await repository.load() == UserPreferences())

        var preferences = UserPreferences()
        preferences.appearance = .dark
        preferences.protectedFolders = ["/Users/a/Keep"]
        try await repository.save(preferences)

        let reloaded = FilePreferencesRepository(storeURL: url)
        #expect(try await reloaded.load() == preferences)
        #expect(await reloaded.protectedFolders() == ["/Users/a/Keep"])
    }

    @Test("The settings model saves changes in order and reports them")
    @MainActor
    func settingsModel() async throws {
        let repository = InMemoryPreferencesRepository()
        let model = SettingsModel(repository: repository, errors: ErrorCenter())
        await model.load()

        var changes: [UserPreferences] = []
        model.onChange = { changes.append($0) }
        model.update { $0.appearance = .light }
        model.update { $0.appearance = .light }
        model.addProtectedFolders([URL(filePath: "/Users/a/Keep"), URL(filePath: "/Users/a/Keep/Inner")])
        model.addExcludedFolders([URL(filePath: "/Users/a/VMs")])
        await model.waitForSaves()

        #expect(changes.count == 3, "Unchanged updates aren't reported")
        #expect(changes.first?.appearance == .system, "onChange receives the previous value")
        let saved = await repository.load()
        #expect(saved.appearance == .light)
        #expect(saved.protectedFolders == ["/Users/a/Keep"])
        #expect(saved.excludedFolders == ["/Users/a/VMs"])

        model.removeProtectedFolder("/Users/a/Keep")
        model.resetToDefaults()
        await model.waitForSaves()
        #expect(await repository.load() == UserPreferences())
    }

    @Test("Large & Old Files follows new defaults unless the filters were changed")
    @MainActor
    func largeOldDefaults() {
        let model = LargeOldFilesViewModel()
        var defaults = LargeOldFilesCriteria()
        defaults.minimumSize = 500_000_000
        model.applyDefaults(defaults)
        #expect(model.criteria == defaults)

        model.criteria.searchText = "movie"
        var newer = defaults
        newer.notModifiedForDays = 90
        model.applyDefaults(newer)
        #expect(model.criteria.searchText == "movie", "Changed filters are kept")
        #expect(model.criteria.notModifiedForDays == nil)

        model.resetFilters()
        #expect(model.criteria == newer)
    }
}

@Suite("Protected folders")
struct ProtectedFolderTests {
    private let policy = PathSafetyPolicy(homeDirectory: URL(filePath: "/Users/tester"))

    private func violation(_ path: String, protected: [String]) -> String? {
        policy.violation(forItemAt: URL(filePath: path), allowedRoots: [URL(filePath: "/Users/tester")], userProtected: protected)
    }

    @Test("A protected folder, anything inside it, and any folder containing it are refused")
    func policyRules() {
        let protected = ["/Users/tester/Projects/Keep"]
        #expect(violation("/Users/tester/Projects/Keep", protected: protected)?.contains("protected in Settings") == true)
        #expect(violation("/Users/tester/Projects/Keep/a/b.txt", protected: protected)?.contains("is in “Keep”") == true)
        #expect(violation("/Users/tester/Projects", protected: protected)?.contains("contains “Keep”") == true)
        #expect(violation("/Users/tester/Projects/Keeper", protected: protected) == nil, "Similar names aren't affected")
        #expect(violation("/Users/tester/Projects/Other", protected: protected) == nil)
    }

    @Test("The cleanup engine reads protected folders and leaves them in place")
    func engineHonorsProtection() async throws {
        let tmp = try TemporaryDirectory()
        let root = resolvedRoot(tmp)
        let kept = try tmp.makeFile("Keep/notes.txt", size: 100)
        let parent = try tmp.makeDirectory("Projects")
        try tmp.makeFile("Projects/Keep/inner.txt", size: 10)
        let movable = try tmp.makeFile("other.txt", size: 100)

        let history = InMemoryHistory()
        let engine = makeEngine(tmp, root: root, history: history, protected: [root.appending(path: "Keep").path, root.appending(path: "Projects/Keep").path])
        let report = await engine.execute(try plan([kept, parent, movable])) { _ in }

        #expect(report.trashedPaths.map { URL(filePath: $0).lastPathComponent } == ["other.txt"])
        #expect(report.notTrashed.allSatisfy { $0.message?.contains("protected in Settings") == true })
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(FileManager.default.fileExists(atPath: parent.path))
    }
}

@Suite("Cleanup history")
struct CleanupHistoryTests {
    @Test("Older history files without the new fields still load")
    func backwardCompatibleRecords() throws {
        let json = """
        [{"allocatedSize": 10, "category": "other", "date": "2026-01-01T00:00:00Z", "id": "\(UUID().uuidString)",
          "kind": 0, "name": "a.txt", "originalPath": "/Users/a/a.txt", "source": "fileBrowser", "status": "trashed",
          "trashPath": "/Users/a/.Trash/a.txt"}]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let records = try decoder.decode([CleanupRecord].self, from: Data(json.utf8))
        #expect(records.first?.fileIdentifier == nil)
        #expect(records.first?.restoredDate == nil)
    }

    @Test("The history file records restores, removes old records, and clears")
    func repositoryOperations() async throws {
        let tmp = try TemporaryDirectory()
        let url = tmp.path("history.json")
        let repository = FileCleanupHistoryRepository(storeURL: url)
        let now = Date()
        func record(_ name: String, daysAgo: Double) -> CleanupRecord {
            let item = SelectedItem(
                identity: FileIdentity(path: "/x/\(name)", kind: .file, fileIdentifier: 7, logicalSize: 1, modificationDate: nil),
                name: name, category: .other, allocatedSize: 1, isSizeKnown: true, isHidden: false
            )
            return CleanupRecord(result: CleanupItemResult(item: item, status: .trashed(nil), fileIdentifier: 7), source: .fileBrowser, date: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let recent = record("recent", daysAgo: 1)
        let old = record("old", daysAgo: 100)
        try await repository.append([recent, old])
        try await repository.markRestored([recent.id], on: now)

        let reloaded = FileCleanupHistoryRepository(storeURL: url)
        let loaded = try await reloaded.loadAll()
        #expect(loaded.first { $0.id == recent.id }?.restoredDate != nil)
        #expect(loaded.first?.fileIdentifier == 7)

        #expect(try await reloaded.removeRecords(before: now.addingTimeInterval(-30 * 86_400)) == 1)
        #expect(try await reloaded.loadAll().map(\.name) == ["recent"])
        try await reloaded.removeAll()
        #expect(try await FileCleanupHistoryRepository(storeURL: url).loadAll().isEmpty)
    }

    @Test("Filters match by result, feature, period and search text")
    func filters() {
        let now = Date()
        let item = SelectedItem(
            identity: FileIdentity(path: "/Users/a/Movies/Clip.mov", kind: .file, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
            name: "Clip.mov", category: .video, allocatedSize: 1, isSizeKnown: true, isHidden: false
        )
        let moved = CleanupRecord(result: CleanupItemResult(item: item, status: .trashed(nil)), source: .largeOldFiles, date: now.addingTimeInterval(-3 * 86_400))
        let skipped = CleanupRecord(result: CleanupItemResult(item: item, status: .skipped("changed")), source: .duplicates, date: now)

        var filter = CleanupHistoryFilter()
        #expect(filter.matches(moved, state: .inTrash, now: now) && filter.matches(skipped, state: .notTrashed, now: now))
        filter.status = .inTrash
        #expect(filter.matches(moved, state: .inTrash, now: now))
        #expect(!filter.matches(moved, state: .gone, now: now))
        filter = CleanupHistoryFilter(status: .notMoved)
        #expect(filter.matches(skipped, state: .notTrashed, now: now) && !filter.matches(moved, state: .inTrash, now: now))
        filter = CleanupHistoryFilter(source: .duplicates)
        #expect(!filter.matches(moved, state: nil, now: now))
        filter = CleanupHistoryFilter(period: .day)
        #expect(!filter.matches(moved, state: nil, now: now) && filter.matches(skipped, state: nil, now: now))
        filter = CleanupHistoryFilter(searchText: "movies")
        #expect(filter.matches(moved, state: nil, now: now), "Search covers the original path")
        filter.searchText = "nothing"
        #expect(!filter.matches(moved, state: nil, now: now))
    }
}

@Suite("Restoring from the Trash")
struct TrashRestorerTests {
    private func setUp() async throws -> (TemporaryDirectory, URL, InMemoryHistory, [CleanupRecord]) {
        let tmp = try TemporaryDirectory()
        let root = resolvedRoot(tmp)
        try tmp.makeFile("Docs/a.txt", size: 100)
        try tmp.makeFile("Docs/b.txt", size: 200)
        try tmp.makeFile("Docs/Folder/c.txt", size: 300)
        let history = InMemoryHistory()
        let engine = makeEngine(tmp, root: root, history: history)
        let docs = root.appending(path: "Docs")
        let report = await engine.execute(try plan([docs.appending(path: "a.txt"), docs.appending(path: "b.txt"), docs.appending(path: "Folder")])) { _ in }
        #expect(report.trashed.count == 3)
        let records = await history.records
        #expect(records.allSatisfy { $0.fileIdentifier != nil }, "The engine records each item's identifier")
        return (tmp, root, history, records)
    }

    private func restorer(_ root: URL) -> TrashRestorer {
        TrashRestorer(policy: PathSafetyPolicy(homeDirectory: root.appending(path: "home"), protectedPrefixes: []))
    }

    private func record(_ records: [CleanupRecord], _ name: String) throws -> CleanupRecord {
        try #require(records.first { $0.name == name })
    }

    @Test("Each item's state: in the Trash, back in place, or gone")
    func states() async throws {
        let (tmp, root, _, records) = try await setUp()
        defer { withExtendedLifetime(tmp) {} }
        let a = try record(records, "a.txt")
        let b = try record(records, "b.txt")
        try FileManager.default.removeItem(atPath: try #require(b.trashPath))
        let folder = try record(records, "Folder")
        try FileManager.default.moveItem(atPath: try #require(folder.trashPath), toPath: folder.originalPath)

        let states = await restorer(root).states(for: records)
        #expect(states[a.id] == .inTrash)
        #expect(states[b.id] == .gone)
        #expect(states[folder.id] == .backInPlace)
    }

    @Test("Items go back to where they were, files and folders alike")
    func restores() async throws {
        let (tmp, root, _, records) = try await setUp()
        defer { withExtendedLifetime(tmp) {} }
        let results = await restorer(root).restore(records, allowedRoots: [root], userProtected: [])
        #expect(results.allSatisfy { $0.isRestored })
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "Docs/a.txt").path))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "Docs/Folder/c.txt").path))
    }

    @Test("Restore never replaces an item, and refuses unsafe or mismatched items")
    func refusals() async throws {
        let (tmp, root, _, records) = try await setUp()
        let a = try record(records, "a.txt")
        let b = try record(records, "b.txt")
        let folder = try record(records, "Folder")
        let restorer = restorer(root)

        // Something new now sits at the original location.
        try tmp.makeFile("Docs/a.txt", size: 5)
        // A different item took the Trash name.
        let bTrash = try #require(b.trashPath)
        try FileManager.default.removeItem(atPath: bTrash)
        try Data([1, 2, 3]).write(to: URL(filePath: bTrash))

        let results = await restorer.restore([a, b], allowedRoots: [root], userProtected: [])
        #expect(results.allSatisfy { !$0.isRestored })
        #expect(try Data(contentsOf: root.appending(path: "Docs/a.txt")).count == 5, "The new file is untouched")
        if case .failed(let reason) = results[1].outcome { #expect(reason.contains("different item")) }

        // Outside the granted folders, or inside a protected folder.
        let outside = await restorer.restore([folder], allowedRoots: [root.appending(path: "Elsewhere")], userProtected: [])
        if case .failed(let reason) = outside[0].outcome { #expect(reason.contains("outside")) } else { Issue.record("Expected failure") }
        let protected = await restorer.restore([folder], allowedRoots: [root], userProtected: [root.appending(path: "Docs").path])
        if case .failed(let reason) = protected[0].outcome { #expect(reason.contains("protected")) } else { Issue.record("Expected failure") }
        #expect(FileManager.default.fileExists(atPath: try #require(folder.trashPath)), "Refused items stay in the Trash")

        // The folder it came from is gone.
        try FileManager.default.removeItem(at: root.appending(path: "Docs"))
        let orphaned = await restorer.restore([folder], allowedRoots: [root], userProtected: [])
        if case .failed(let reason) = orphaned[0].outcome { #expect(reason.contains("no longer exists")) } else { Issue.record("Expected failure") }
    }

    @Test("Records whose Trash path isn't in a Trash folder are never moved")
    func trashFolderRequired() async throws {
        let tmp = try TemporaryDirectory()
        let root = resolvedRoot(tmp)
        let elsewhere = try tmp.makeFile("Elsewhere/a.txt", size: 10)
        let item = SelectedItem(
            identity: FileIdentity(path: root.appending(path: "Docs/a.txt").path, kind: .file, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
            name: "a.txt", category: .other, allocatedSize: 10, isSizeKnown: true, isHidden: false
        )
        try tmp.makeDirectory("Docs")
        let record = CleanupRecord(result: CleanupItemResult(item: item, status: .trashed(elsewhere)), source: .fileBrowser, date: Date())
        let results = await restorer(root).restore([record], allowedRoots: [root], userProtected: [])
        #expect(!results[0].isRestored)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    @Test("The history view model filters, summarizes, puts items back and clears")
    @MainActor
    func viewModel() async throws {
        let (tmp, root, history, records) = try await setUp()
        defer { withExtendedLifetime(tmp) {} }
        let actions = RecordingFileActions()
        let model = CleanupHistoryViewModel(history: history, restorer: restorer(root), actions: actions, errors: ErrorCenter())
        model.grantedRoots = { [root] }
        var restoredPaths: [String] = []
        model.onItemsRestored = { restoredPaths = $0 }
        await model.load()

        #expect(model.summary.movedCount == 3)
        #expect(model.summary.inTrashCount == 3)
        #expect(model.visibleRecords.count == 3)
        model.filter.searchText = "Folder"
        #expect(model.visibleRecords.map(\.name) == ["Folder"])
        model.filter = CleanupHistoryFilter()

        let a = try record(records, "a.txt")
        model.showInTrash([a.id])
        #expect(actions.revealed.last == [try #require(a.trashURL)])

        await model.restore([a.id])
        #expect(model.restoreResults?.first?.isRestored == true)
        #expect(restoredPaths == [a.originalPath])
        #expect(model.record(id: a.id)?.restoredDate != nil)
        #expect(!model.canRestore(try #require(model.record(id: a.id))), "Restored items can't be restored again")
        #expect(model.state(of: try #require(model.record(id: a.id))) == .backInPlace)
        #expect(model.summary.restoredCount == 1)

        await model.clearHistory()
        #expect(model.records.isEmpty)
        #expect(await history.records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: try #require(record(records, "b.txt").trashPath)), "Clearing history never touches items")
    }

    @Test("Retention removes only records older than the chosen period")
    @MainActor
    func retentionInViewModel() async throws {
        let history = InMemoryHistory()
        let now = Date()
        let item = SelectedItem(
            identity: FileIdentity(path: "/x/a", kind: .file, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
            name: "a", category: .other, allocatedSize: 1, isSizeKnown: true, isHidden: false
        )
        try await history.append([
            CleanupRecord(result: CleanupItemResult(item: item, status: .skipped("x")), source: .fileBrowser, date: now.addingTimeInterval(-10 * 86_400)),
            CleanupRecord(result: CleanupItemResult(item: item, status: .skipped("x")), source: .fileBrowser, date: now.addingTimeInterval(-60 * 86_400)),
        ])
        let model = CleanupHistoryViewModel(history: history, restorer: TrashRestorer(), actions: RecordingFileActions(), errors: ErrorCenter())
        var changed = false
        model.onHistoryChanged = { changed = true }

        await model.applyRetention(.forever, now: now)
        #expect(await history.records.count == 2)
        await model.applyRetention(.thirtyDays, now: now)
        #expect(await history.records.count == 1)
        #expect(changed)
    }
}

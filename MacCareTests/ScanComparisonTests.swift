import Foundation
import Testing
@testable import MacCare

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let mb: Int64 = 1_000_000
private let gb: Int64 = 1_000_000_000
private let homeID = UUID()

private func file(_ name: String, _ size: Int64) -> FileNode {
    .leaf(name: name, kind: .file, category: .other, flags: [], logicalSize: size, allocatedSize: size, modificationDate: now)
}

private func folder(_ name: String, kind: FileNode.Kind = .directory, _ children: [FileNode]) -> FileNode {
    .container(name: name, kind: kind, category: .other, flags: [], modificationDate: now, children: children.sorted(by: FileNode.largestFirst))
}

private func result(_ root: FileNode, at date: Date = now, options: ScanOptions = ScanOptions()) -> ScanResult {
    ScanResult(
        rootURL: URL(filePath: "/Users/test", directoryHint: .isDirectory),
        root: root, startedAt: date, duration: .seconds(1), issues: [], totalIssueCount: 0,
        statistics: ScanStatistics(), options: options
    )
}

private func snapshot(_ root: FileNode, at date: Date = now, options: ScanOptions = ScanOptions()) -> FolderSnapshot {
    FolderSnapshot(result: result(root, at: date, options: options), locationID: homeID)
}

/// A Home folder whose Downloads, Library caches and Xcode data can be sized as needed.
private func home(downloads: Int64 = 1 * gb, caches: Int64 = 500 * mb, derivedData: Int64 = 2 * gb, logs: Int64 = 50 * mb, movies: Int64 = 3 * gb) -> FileNode {
    folder("test", [
        folder("Downloads", [file("Setup.dmg", downloads)]),
        folder("Library", [
            folder("Caches", [file("cache.db", caches)]),
            folder("Logs", [file("install.log", logs)]),
            folder("Developer", [folder("Xcode", [folder("DerivedData", [file("Index.db", derivedData)])])]),
        ]),
        folder("Movies", [file("Holiday.mov", movies)]),
    ])
}

// MARK: - Snapshots

@Suite("Folder snapshot")
struct FolderSnapshotTests {
    @Test func keepsFoldersBigEnoughAndDeepEnough() {
        let snapshot = snapshot(folder("test", [
            folder("Big", [folder("A", [folder("B", [folder("C", [folder("D", [file("x", 50 * mb)])])])])]),
            folder("Small", [file("y", 5 * mb)]),
            folder("Photos Library.photoslibrary", kind: .package, [folder("originals", [file("z", 40 * mb)])]),
            file("loose.bin", 90 * mb),
        ]))

        #expect(snapshot.folders["Big"] == 50 * mb)
        #expect(snapshot.folders["Big/A/B/C"] == 50 * mb, "Four levels deep are kept")
        #expect(snapshot.folders["Big/A/B/C/D"] == nil, "Deeper folders aren't")
        #expect(snapshot.folders["Small"] == nil, "Folders under 10 MB aren't kept")
        #expect(snapshot.folders["Photos Library.photoslibrary"] == 40 * mb)
        #expect(snapshot.folders["Photos Library.photoslibrary/originals"] == nil, "Packages are single items")
        #expect(snapshot.folders["loose.bin"] == nil, "Only folders")
        #expect(snapshot.totalSize == 50 * mb + 5 * mb + 40 * mb + 90 * mb)
    }

    @Test func recordsTheSettingsThatChangeWhatsCounted() throws {
        var options = ScanOptions()
        options.includeHiddenFiles = false
        options.excludedPaths = ["/b", "/a"]
        let saved = snapshot(home(), options: options)
        #expect(!saved.includesHiddenFiles)
        #expect(saved.excludedPaths == ["/a", "/b"])

        let decoded = try JSONDecoder().decode(FolderSnapshot.self, from: JSONEncoder().encode(saved))
        #expect(decoded == saved)
    }
}

// MARK: - Comparison

@Suite("Scan comparison")
struct ScanComparisonTests {
    @Test func listsFoldersThatGrewOrShrank() {
        let before = snapshot(home(), at: now)
        let after = snapshot(home(downloads: 7 * gb, movies: 1 * gb), at: now.addingTimeInterval(86_400))
        let comparison = ScanComparison(previous: before, current: after)

        #expect(comparison.since == now)
        #expect(comparison.totalDelta == 4 * gb)
        #expect(comparison.changes.map(\.path) == ["Downloads", "Movies"], "Biggest change first")
        #expect(comparison.grew.first?.delta == 6 * gb)
        #expect(comparison.shrank.first?.delta == -2 * gb)
        #expect(comparison.isLikeForLike)
    }

    @Test func ignoresSmallChanges() {
        let comparison = ScanComparison(previous: snapshot(home()), current: snapshot(home(caches: 560 * mb)))
        #expect(comparison.changes.isEmpty, "60 MB is under the 100 MB threshold")
    }

    @Test func pointsAtTheSubfolderWhereTheSpaceWent() throws {
        let comparison = ScanComparison(previous: snapshot(home()), current: snapshot(home(derivedData: 6 * gb)))
        let change = try #require(comparison.changes.first)
        #expect(change.path == "Library/Developer/Xcode/DerivedData", "All of Library's growth is in DerivedData")
        #expect(change.name == "DerivedData")
        #expect(change.parentPath == "Library/Developer/Xcode")
        #expect(change.before == 2 * gb)
        #expect(change.after == 6 * gb)
    }

    @Test func namesTheMainPartsWhenGrowthIsSpread() throws {
        let comparison = ScanComparison(previous: snapshot(home()), current: snapshot(home(caches: 2 * gb, derivedData: 3_700 * mb)))
        let change = try #require(comparison.changes.first)
        #expect(change.path == "Library", "Neither subfolder accounts for three quarters of the growth")
        #expect(change.delta == 3_200 * mb)
        #expect(change.mainParts == ["Developer", "Caches"], "Biggest part first")
    }

    @Test func equalChangesAreAlwaysInTheSameOrder() {
        for _ in 0..<20 {
            let comparison = ScanComparison(previous: snapshot(home()), current: snapshot(home(downloads: 2 * gb, movies: 4 * gb)))
            #expect(comparison.changes.map(\.path) == ["Downloads", "Movies"], "Ties are listed by path")
        }
    }

    @Test func foldersThatAppearOrDisappearCountFromZero() throws {
        let before = snapshot(folder("test", [folder("Downloads", [file("a", 20 * mb)])]))
        let after = snapshot(folder("test", [
            folder("Downloads", [file("a", 20 * mb)]),
            folder("Projects", [file("b", 300 * mb)]),
        ]))
        let change = try #require(ScanComparison(previous: before, current: after).changes.first)
        #expect(change.path == "Projects")
        #expect(change.before == nil)
        #expect(change.delta == 300 * mb)

        let gone = try #require(ScanComparison(previous: after, current: before).changes.first)
        #expect(gone.after == nil)
        #expect(gone.delta == -300 * mb)
    }

    @Test func notesChangedScanSettings() {
        var options = ScanOptions()
        options.includeHiddenFiles = false
        let comparison = ScanComparison(previous: snapshot(home()), current: snapshot(home(downloads: 5 * gb), options: options))
        #expect(!comparison.isLikeForLike)
        #expect(comparison.growthSentence() == nil, "Notifications never report growth that may come from settings")
    }

    @Test func growthSentenceNamesTheBiggestGrowth() throws {
        let comparison = ScanComparison(previous: snapshot(home()), current: snapshot(home(downloads: 7 * gb)))
        let sentence = try #require(comparison.growthSentence())
        #expect(sentence.hasPrefix("Since the scan "))
        #expect(sentence.hasSuffix(", Downloads grew \((6 * gb).formattedBytes)."))
    }

    @Test func nothingGrewMeansNoSentence() {
        let comparison = ScanComparison(previous: snapshot(home()), current: snapshot(home(movies: 1 * gb)))
        #expect(comparison.growthSentence() == nil)
    }
}

// MARK: - Storage

@Suite("Folder snapshot storage")
struct FolderSnapshotRepositoryTests {
    private func snapshot(location: UUID, daysAgo: Double) -> FolderSnapshot {
        FolderSnapshot(result: result(home(), at: now.addingTimeInterval(-daysAgo * 86_400)), locationID: location)
    }

    @Test func keepsTheNewestFewOfEachLocation() async throws {
        let tmp = try TemporaryDirectory()
        let store = FileFolderSnapshotRepository(storeURL: tmp.path("folder-snapshots.json"), perLocation: 2, maxStored: 3)
        let home = UUID(), work = UUID()
        for day in [5.0, 4, 3, 2] { try await store.save(snapshot(location: home, daysAgo: day)) }
        try await store.save(snapshot(location: work, daysAgo: 1))

        let homeSnapshots = try await store.snapshots(for: home)
        #expect(homeSnapshots.map(\.scannedAt) == [2.0, 3].map { now.addingTimeInterval(-$0 * 86_400) }, "Newest first, two per location")
        #expect(try await store.snapshots(for: work).count == 1)

        // A new store reads the same file.
        let reopened = FileFolderSnapshotRepository(storeURL: tmp.path("folder-snapshots.json"))
        #expect(try await reopened.snapshots(for: home) == homeSnapshots)
    }
}

// MARK: - Scanning

private actor MemorySummaries: ScanSummaryRepository {
    private var saved: [ScanSummary] = []
    func loadRecent() -> [ScanSummary] { saved }
    func save(_ summary: ScanSummary) { saved.insert(summary, at: 0) }
}

@Suite("Scans compare with the previous scan")
@MainActor
struct ScanComparisonFlowTests {
    @Test func secondScanComparesWithTheFirst() async throws {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("Documents/notes.txt", size: 2_000)
        let snapshots = InMemoryFolderSnapshotRepository()
        let useCase = ScanLocationUseCase(
            scanner: FileSystemScanner(), access: FixedLocationAccess(root: tmp.url),
            summaries: MemorySummaries(), snapshots: snapshots
        )
        let location = ScanLocation(id: UUID(), displayName: "Home", path: tmp.url.path, bookmarkData: Data(), addedAt: now)

        let first = try await useCase.execute(location: location, options: ScanOptions()) { _ in }
        #expect(first.comparison == nil, "Nothing to compare the first scan with")

        try tmp.makeFile("Downloads/Setup.dmg", size: 50_000)
        let second = try await useCase.execute(location: location, options: ScanOptions()) { _ in }
        let comparison = try #require(second.comparison)
        #expect(comparison.scanID == second.result.id)
        #expect(comparison.since == first.result.startedAt)
        #expect(comparison.totalDelta > 0)
        #expect(try await snapshots.snapshots(for: location.id).count == 2)
    }

    @Test func theComparisonIsRestoredAtLaunch() async throws {
        let summaries = MemorySummaries()
        let snapshots = InMemoryFolderSnapshotRepository()
        let earlier = result(home(), at: now)
        let later = result(home(downloads: 7 * gb), at: now.addingTimeInterval(86_400))
        await snapshots.save(FolderSnapshot(result: earlier, locationID: homeID))
        await snapshots.save(FolderSnapshot(result: later, locationID: homeID))
        await summaries.save(ScanSummary(result: later, locationID: homeID))

        let useCase = ScanLocationUseCase(scanner: FileSystemScanner(), access: FixedLocationAccess(root: URL(filePath: "/tmp")), summaries: summaries)
        let model = ScanSessionModel(useCase: useCase, summaries: summaries, snapshots: snapshots, errors: ErrorCenter())
        await model.loadSummaries()

        let comparison = try #require(model.latestComparison)
        #expect(comparison.scanID == later.id)
        #expect(comparison.changes.first?.path == "Downloads")
    }
}

// MARK: - Notification

@Suite("Automatic scan notification and changes")
struct AutomaticScanChangeNotificationTests {
    @Test func leadsWithTheBiggestGrowth() {
        let comparison = ScanComparison(previous: snapshot(home()), current: snapshot(home(downloads: 7 * gb)))
        let notification = AppNotification.automaticScanFinished(location: "Home", report: nil, comparison: comparison)
        #expect(notification.body.hasPrefix("Since the scan "))
        #expect(notification.body.hasSuffix("Smart Care found nothing to clean up."))
    }

    @Test func staysTheSameWithoutAComparison() {
        let plain = AppNotification.automaticScanFinished(location: "Home", report: nil)
        #expect(plain.body == "Smart Care found nothing to clean up.")
    }
}

// MARK: - Opening a change

@Suite("Opening a change")
@MainActor
struct OpeningAChangeTests {
    @Test func analyzerOpensTheFolderOrTheNearestOneAbove() {
        let scanned = result(home())
        let analyzer = StorageAnalyzerViewModel()

        #expect(analyzer.openFolder(relativePath: "Library/Developer/Xcode", in: scanned))
        #expect(analyzer.currentNode(in: scanned).name == "Xcode")
        #expect(analyzer.breadcrumbs(in: scanned).map(\.name) == ["test", "Library", "Developer", "Xcode"])

        #expect(!analyzer.openFolder(relativePath: "Library/Gone/Deeper", in: scanned), "A folder that's gone isn't opened")
        #expect(analyzer.currentNode(in: scanned).name == "Library", "The nearest folder above it is")
    }

    /// Scans a temporary home folder through the whole app, and compares the scan with itself so
    /// the comparison belongs to the latest result.
    private func scannedApp() async throws -> (TestApp, ScanComparison, TemporaryDirectory) {
        let tmp = try TemporaryDirectory()
        try tmp.makeFile("Library/Caches/com.example.Editor/cache.db", size: 40_000)
        let location = ScanLocation(id: UUID(), displayName: "Home", path: tmp.url.path, bookmarkData: Data(), addedAt: now)
        let app = await TestApp(home: tmp.url, locations: [location])
        app.state.startScan(of: location, showAnalyzer: false)
        await app.state.scan.waitForCurrentScan()
        guard case .completed(_, let scanned) = app.state.scan.phase else {
            throw CancellationError()
        }
        let snapshot = FolderSnapshot(result: scanned, locationID: location.id)
        return (app, ScanComparison(previous: snapshot, current: snapshot), tmp)
    }

    private func change(_ path: String) -> ScanComparison.Change {
        ScanComparison.Change(path: path, before: 2 * gb, after: 1 * gb, delta: -1 * gb, mainParts: [])
    }

    @Test func opensInTheStorageAnalyzer() async throws {
        let (app, comparison, _) = try await scannedApp()
        guard case .completed(_, let scanned) = app.state.scan.phase else { return }
        #expect(app.state.canShowInAnalyzer(comparison))

        app.state.showInAnalyzer(change("Library/Caches/com.example.Editor"), of: comparison)
        #expect(app.state.selection == .storageAnalyzer)
        #expect(app.state.analyzer.displayMode == .list)
        #expect(app.state.analyzer.currentNode(in: scanned).name == "com.example.Editor")
    }

    @Test func showsInFinder() async throws {
        let (app, comparison, home) = try await scannedApp()
        defer { withExtendedLifetime(home) {} }

        app.state.showInFinder(change("Library/Caches/com.example.Editor"), of: comparison)
        app.state.showInFinder(change("Library/Caches/Gone/Deeper"), of: comparison)

        let revealed = app.fileActions.revealed.map { $0.map(\.lastPathComponent) }
        #expect(revealed == [["com.example.Editor"], ["Caches"]], "A folder that's gone shows the nearest one above it")
    }

    @Test func aComparisonFromAnotherScanDoesNothing() async throws {
        let (app, _, _) = try await scannedApp()
        let other = ScanComparison(previous: snapshot(home()), current: snapshot(home()))
        #expect(!app.state.canShowInAnalyzer(other), "Only the latest result is in memory")

        app.state.showInAnalyzer(change("Library"), of: other)
        app.state.showInFinder(change("Library"), of: other)
        #expect(app.state.selection == .dashboard)
        #expect(app.fileActions.revealed.isEmpty)
    }
}

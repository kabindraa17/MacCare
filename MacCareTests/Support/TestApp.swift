import Foundation
@testable import MacCare

/// Builds a whole `AppState` around a temporary folder that stands in for the home folder, with
/// in-memory storage and fakes for everything that would touch the system. Nothing is written
/// outside the folder, and moving to the Trash moves into a `.Trash` folder inside it.
@MainActor
struct TestApp {
    let state: AppState
    let notifier: SilentNotifier
    let fileActions: RecordingFileActions
    let snapshots: InMemoryFolderSnapshotRepository

    init(
        home: URL,
        locations: [ScanLocation],
        preferences: UserPreferences = UserPreferences(),
        scanner: any FileSystemScanning = FileSystemScanner()
    ) async {
        notifier = SilentNotifier()
        fileActions = RecordingFileActions()
        snapshots = InMemoryFolderSnapshotRepository()
        let access = FixedLocationAccess(root: home)
        let history = InMemoryHistory()
        let preferencesRepository = InMemoryPreferencesRepository(preferences)
        let container = DependencyContainer(
            scanner: scanner,
            volumeInfo: FixedVolumeInfo(info: VolumeInfo(
                name: "Macintosh HD", formatDescription: nil, totalCapacity: 500_000_000_000,
                availableCapacity: 200_000_000_000, availableForImportantUsage: 200_000_000_000
            )),
            locationRepository: TestAppLocations(locations),
            summaryRepository: TestAppSummaries(),
            historyRepository: history,
            locationAccess: access,
            directoryLister: FileSystemBrowser(),
            folderSizer: FolderSizeCalculator(),
            metadataReader: FileMetadataService(),
            cleanupEngine: SafeCleanupEngine(
                trash: FakeTrash(trashDirectory: home.appending(path: ".Trash")), policy: PathSafetyPolicy(),
                history: history, access: access, protectedFolders: preferencesRepository
            ),
            fileActions: fileActions,
            folderPicker: TestAppFolderPicker(),
            runningApplications: FakeRunningApplications(),
            preferencesRepository: preferencesRepository,
            notifier: notifier,
            folderSnapshots: snapshots,
            homeDirectory: home
        )
        state = AppState(container: container)
        await state.settings.load()
        await state.locations.load()
    }
}

/// Scan locations fixed at creation.
actor TestAppLocations: ScanLocationRepository {
    let locations: [ScanLocation]
    init(_ locations: [ScanLocation]) { self.locations = locations }
    func loadLocations() -> [ScanLocation] { locations }
    func addLocation(for url: URL) -> ScanLocation { locations[0] }
    func removeLocation(id: UUID) {}
    func beginAccess(to location: ScanLocation) -> SecurityScopedAccess {
        SecurityScopedAccess(url: URL(filePath: location.path, directoryHint: .isDirectory))
    }
}

/// Scan summaries in memory. Saving a summary again replaces it, as the file repository does.
actor TestAppSummaries: ScanSummaryRepository {
    private var saved: [ScanSummary] = []
    func loadRecent() -> [ScanSummary] { saved }
    func save(_ summary: ScanSummary) {
        saved.removeAll { $0.id == summary.id }
        saved.insert(summary, at: 0)
    }
}

/// A folder picker that's always cancelled.
struct TestAppFolderPicker: FolderPicking {
    func pickFolders(prompt: String, message: String, startingAt directory: URL?) async -> [URL] { [] }
}

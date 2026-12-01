import Foundation
import Observation

/// Root of the app's shared state. Feature view models live here so their state (such as the
/// analyzer's drill-down position) survives switching between sidebar sections.
@Observable
@MainActor
final class AppState {
    var selection: SidebarItem? = .dashboard

    let errors: ErrorCenter
    let settings: SettingsModel
    let locations: ScanLocationsModel
    let scan: ScanSessionModel
    let dashboard: DashboardViewModel
    let analyzer: StorageAnalyzerViewModel
    let browser: FileBrowserViewModel
    let largeFiles: LargeOldFilesViewModel
    let duplicates: DuplicatesViewModel
    let junk: RuleCleanupViewModel
    let developer: RuleCleanupViewModel
    let applications: ApplicationsViewModel
    let history: CleanupHistoryViewModel
    let diagnostics: DiagnosticsViewModel
    let smartCare: SmartCareViewModel
    let similarPhotos: SimilarPhotosViewModel
    /// File actions and selection for the Storage Analyzer.
    let analyzerFiles: FileOperationsModel
    /// File actions and selection for the File Browser.
    let browserFiles: FileOperationsModel
    /// File actions and selection for Large & Old Files.
    let largeFilesFiles: FileOperationsModel
    /// File actions and selection for the Duplicate Finder.
    let duplicatesFiles: FileOperationsModel
    /// File actions and selection for the Smart Junk Cleaner.
    let junkFiles: FileOperationsModel
    /// File actions and selection for Developer Cleanup.
    let developerFiles: FileOperationsModel
    /// File actions, uninstalling and leftovers for Applications.
    let applicationsFiles: FileOperationsModel
    /// File actions and selection for System Diagnostics.
    let diagnosticsFiles: FileOperationsModel
    /// File actions and selection for Smart Care.
    let smartCareFiles: FileOperationsModel
    /// File actions and selection for Similar Photos.
    let similarPhotosFiles: FileOperationsModel

    /// Every feature's file operations, for keeping selections consistent.
    private var allOperations: [FileOperationsModel] {
        [analyzerFiles, browserFiles, largeFilesFiles, duplicatesFiles, junkFiles, developerFiles, applicationsFiles, diagnosticsFiles, smartCareFiles, similarPhotosFiles]
    }

    /// Features whose selections refer to the current scan result.
    private var scanResultOperations: [FileOperationsModel] {
        [analyzerFiles, largeFilesFiles, duplicatesFiles, junkFiles, developerFiles, diagnosticsFiles, smartCareFiles, similarPhotosFiles]
    }

    @ObservationIgnored private var didBootstrap = false

    init(container: DependencyContainer) {
        let errors = ErrorCenter()
        self.errors = errors
        settings = SettingsModel(repository: container.preferencesRepository, errors: errors)
        locations = ScanLocationsModel(
            repository: container.locationRepository,
            access: container.locationAccess,
            picker: container.folderPicker,
            errors: errors
        )
        scan = ScanSessionModel(
            useCase: container.scanLocationUseCase,
            summaries: container.summaryRepository,
            errors: errors
        )
        dashboard = DashboardViewModel(volumeInfo: container.volumeInfo, history: container.historyRepository)
        analyzer = StorageAnalyzerViewModel()
        browser = FileBrowserViewModel(
            access: container.locationAccess,
            lister: container.directoryLister,
            sizer: container.folderSizer
        )
        largeFiles = LargeOldFilesViewModel()

        func makeOperations(_ source: CleanupSource) -> FileOperationsModel {
            FileOperationsModel(
                source: source,
                actions: container.fileActions,
                engine: container.cleanupEngine,
                metadataReader: container.metadataReader,
                sizer: container.folderSizer,
                errors: errors
            )
        }
        analyzerFiles = makeOperations(.storageAnalyzer)
        browserFiles = makeOperations(.fileBrowser)
        largeFilesFiles = makeOperations(.largeOldFiles)
        duplicatesFiles = makeOperations(.duplicates)
        junkFiles = makeOperations(.junkCleaner)
        developerFiles = makeOperations(.developerCleanup)
        applicationsFiles = makeOperations(.applications)
        diagnosticsFiles = makeOperations(.diagnostics)
        smartCareFiles = makeOperations(.smartCare)
        similarPhotosFiles = makeOperations(.similarPhotos)

        duplicates = DuplicatesViewModel(
            selection: duplicatesFiles.selection,
            finder: container.duplicateFinder,
            homeDirectory: container.homeDirectory
        )
        junk = RuleCleanupViewModel(module: .junk, homeDirectory: container.homeDirectory, runningApplications: container.runningApplications)
        developer = RuleCleanupViewModel(module: .developer, homeDirectory: container.homeDirectory, runningApplications: container.runningApplications)
        applications = ApplicationsViewModel(
            inventory: container.applicationInventory,
            lookup: container.applicationLookup,
            runningApplications: container.runningApplications,
            sizer: container.folderSizer,
            homeDirectory: container.homeDirectory
        )
        history = CleanupHistoryViewModel(
            history: container.historyRepository,
            restorer: container.trashRestorer,
            actions: container.fileActions,
            errors: errors
        )
        diagnostics = DiagnosticsViewModel(volumeInfo: container.volumeInfo, homeDirectory: container.homeDirectory)
        smartCare = SmartCareViewModel(
            selection: smartCareFiles.selection,
            homeDirectory: container.homeDirectory,
            runningApplications: container.runningApplications
        )
        similarPhotos = SimilarPhotosViewModel(
            selection: similarPhotosFiles.selection,
            finder: container.similarPhotoFinder,
            homeDirectory: container.homeDirectory
        )

        duplicatesFiles.adviser = { [weak self] in self?.duplicates.advice(for: $0) ?? .none }
        junkFiles.adviser = { [weak self] in self?.junk.advice(for: $0) ?? .none }
        developerFiles.adviser = { [weak self] in self?.developer.advice(for: $0) ?? .none }
        applicationsFiles.adviser = { [weak self] in self?.applications.advice(for: $0) ?? .none }
        diagnosticsFiles.adviser = { [weak self] in self?.diagnostics.advice(for: $0) ?? .none }
        smartCareFiles.adviser = { [weak self] in self?.smartCare.advice(for: $0) ?? .none }
        similarPhotosFiles.adviser = { [weak self] in self?.similarPhotos.advice(for: $0) ?? .none }

        for operations in allOperations {
            operations.onItemsTrashed = { [weak self] in self?.itemsMovedToTrash($0) }
        }

        let locations = locations
        let settings = settings
        applications.grantedRoots = { await locations.openAllAccess() }
        history.grantedRoots = { await locations.openAllAccess() }
        history.protectedFolders = { settings.preferences.protectedFolders }
        history.onHistoryChanged = { [weak self] in
            Task { await self?.dashboard.loadCleanupActivity() }
        }
        history.onItemsRestored = { [weak self] in self?.browser.itemsWereRestored($0) }
        settings.onChange = { [weak self] old in self?.settingsChanged(from: old) }

        scan.announce = Announcer.announce
        duplicates.announce = Announcer.announce
        similarPhotos.announce = Announcer.announce
        history.announce = Announcer.announce
        for operations in allOperations {
            operations.announce = Announcer.announce
        }
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        dashboard.refresh()
        await settings.load()
        largeFiles.applyDefaults(settings.preferences.largeOldFilesDefaults)
        await history.applyRetention(settings.preferences.historyRetention)
        await locations.load()
        _ = await locations.openAllAccess()
        await scan.loadSummaries()
        await dashboard.loadCleanupActivity()
        analyzer.ensureSelection(in: locations.locations)
        browser.ensureSelection(in: locations.locations)
    }

    /// Starts scanning a location. A new scan starts a new selection session in every feature
    /// that works from scan results. By default the Storage Analyzer is shown; features with their
    /// own scan progress (such as Large & Old Files) pass `showAnalyzer: false` to stay put.
    func startScan(of location: ScanLocation, showAnalyzer: Bool = true) {
        guard !scan.isScanning else { return }
        analyzer.selectedLocationID = location.id
        if showAnalyzer { selection = .storageAnalyzer }
        for operations in scanResultOperations {
            operations.selection.clear()
        }
        duplicates.reset()
        similarPhotos.reset()
        scan.options = settings.preferences.scanOptions
        scan.start(location)
    }

    /// Opens the Storage Analyzer at the folder containing `path`, with the item highlighted.
    func showInAnalyzer(path: String) {
        guard case .completed(_, let result) = scan.phase else { return }
        analyzer.displayMode = .list
        if analyzer.showItem(atPath: path, in: result) {
            selection = .storageAnalyzer
        }
    }

    /// Keeps every view consistent after items move to the Trash, whichever feature moved them.
    private func itemsMovedToTrash(_ paths: [String]) {
        scan.applyRemoval(ofPaths: paths)
        for operations in allOperations {
            operations.selection.deselect(paths: paths)
        }
        duplicates.itemsWereRemoved(paths)
        similarPhotos.itemsWereRemoved(paths)
        browser.itemsWereRemoved(paths)
        applications.itemsWereRemoved(paths)
        Task {
            await dashboard.loadCleanupActivity()
            await history.load()
        }
    }

    /// Applies changed settings to the features that use them. Scan settings apply to the next scan.
    private func settingsChanged(from old: UserPreferences) {
        let new = settings.preferences
        if new.largeOldFilesDefaults != old.largeOldFilesDefaults {
            largeFiles.applyDefaults(new.largeOldFilesDefaults)
        }
        if new.historyRetention != old.historyRetention {
            Task { await history.applyRetention(new.historyRetention) }
        }
    }
}

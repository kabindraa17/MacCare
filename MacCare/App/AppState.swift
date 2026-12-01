import Foundation
import Observation

/// Root of the app's shared state. Feature view models live here so their state (such as the
/// analyzer's drill-down position) survives switching between sidebar sections.
@Observable
@MainActor
final class AppState {
    var selection: SidebarItem? = .dashboard

    let errors: ErrorCenter
    let locations: ScanLocationsModel
    let scan: ScanSessionModel
    let dashboard: DashboardViewModel
    let analyzer: StorageAnalyzerViewModel
    let browser: FileBrowserViewModel
    let largeFiles: LargeOldFilesViewModel
    let duplicates: DuplicatesViewModel
    let junk: RuleCleanupViewModel
    let developer: RuleCleanupViewModel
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

    /// Every feature's file operations, for keeping selections consistent.
    private var allOperations: [FileOperationsModel] {
        [analyzerFiles, browserFiles, largeFilesFiles, duplicatesFiles, junkFiles, developerFiles]
    }

    /// Features whose selections refer to the current scan result.
    private var scanResultOperations: [FileOperationsModel] {
        [analyzerFiles, largeFilesFiles, duplicatesFiles, junkFiles, developerFiles]
    }

    @ObservationIgnored private var didBootstrap = false

    init(container: DependencyContainer) {
        let errors = ErrorCenter()
        self.errors = errors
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

        duplicates = DuplicatesViewModel(
            selection: duplicatesFiles.selection,
            finder: container.duplicateFinder,
            homeDirectory: container.homeDirectory
        )
        junk = RuleCleanupViewModel(module: .junk, homeDirectory: container.homeDirectory, runningApplications: container.runningApplications)
        developer = RuleCleanupViewModel(module: .developer, homeDirectory: container.homeDirectory, runningApplications: container.runningApplications)

        duplicatesFiles.adviser = { [weak self] in self?.duplicates.advice(for: $0) ?? .none }
        junkFiles.adviser = { [weak self] in self?.junk.advice(for: $0) ?? .none }
        developerFiles.adviser = { [weak self] in self?.developer.advice(for: $0) ?? .none }

        for operations in allOperations {
            operations.onItemsTrashed = { [weak self] in self?.itemsMovedToTrash($0) }
        }
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        dashboard.refresh()
        await locations.load()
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
        browser.itemsWereRemoved(paths)
        Task { await dashboard.loadCleanupActivity() }
    }
}

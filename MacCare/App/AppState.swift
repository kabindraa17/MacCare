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
    /// File actions and selection for the Storage Analyzer.
    let analyzerFiles: FileOperationsModel
    /// File actions and selection for the File Browser.
    let browserFiles: FileOperationsModel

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

        analyzerFiles.onItemsTrashed = { [weak self] in self?.itemsMovedToTrash($0) }
        browserFiles.onItemsTrashed = { [weak self] in self?.itemsMovedToTrash($0) }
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

    /// Starts scanning a location and shows the Storage Analyzer. A new scan starts a new selection session.
    func startScan(of location: ScanLocation) {
        analyzer.selectedLocationID = location.id
        selection = .storageAnalyzer
        analyzerFiles.selection.clear()
        scan.start(location)
    }

    /// Keeps every view consistent after items move to the Trash, whichever feature moved them.
    private func itemsMovedToTrash(_ paths: [String]) {
        scan.applyRemoval(ofPaths: paths)
        analyzerFiles.selection.deselect(paths: paths)
        browserFiles.selection.deselect(paths: paths)
        browser.itemsWereRemoved(paths)
        Task { await dashboard.loadCleanupActivity() }
    }
}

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

    @ObservationIgnored private var didBootstrap = false

    init(container: DependencyContainer) {
        let errors = ErrorCenter()
        self.errors = errors
        locations = ScanLocationsModel(
            repository: container.locationRepository,
            picker: container.folderPicker,
            errors: errors
        )
        scan = ScanSessionModel(
            useCase: container.scanLocationUseCase,
            summaries: container.summaryRepository,
            errors: errors
        )
        dashboard = DashboardViewModel(volumeInfo: container.volumeInfo)
        analyzer = StorageAnalyzerViewModel()
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        dashboard.refresh()
        await locations.load()
        await scan.loadSummaries()
        analyzer.ensureSelection(in: locations.locations)
    }

    /// Starts scanning a location and shows the Storage Analyzer.
    func startScan(of location: ScanLocation) {
        analyzer.selectedLocationID = location.id
        selection = .storageAnalyzer
        scan.start(location)
    }
}

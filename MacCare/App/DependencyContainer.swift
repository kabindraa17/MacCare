import Foundation

/// Builds and owns the app's services. Tests construct it with fakes.
@MainActor
final class DependencyContainer {
    let scanner: any FileSystemScanning
    let volumeInfo: any VolumeInfoProviding
    let locationRepository: any ScanLocationRepository
    let summaryRepository: any ScanSummaryRepository
    let folderPicker: any FolderPicking

    init(
        scanner: any FileSystemScanning,
        volumeInfo: any VolumeInfoProviding,
        locationRepository: any ScanLocationRepository,
        summaryRepository: any ScanSummaryRepository,
        folderPicker: any FolderPicking
    ) {
        self.scanner = scanner
        self.volumeInfo = volumeInfo
        self.locationRepository = locationRepository
        self.summaryRepository = summaryRepository
        self.folderPicker = folderPicker
    }

    var scanLocationUseCase: ScanLocationUseCase {
        ScanLocationUseCase(scanner: scanner, locations: locationRepository, summaries: summaryRepository)
    }

    /// Production wiring. Data lives in Application Support, which resolves to the app's
    /// sandbox container (`~/Library/Containers/com.kabindra.MacCare/Data/Library/Application Support/MacCare`).
    static func live() -> DependencyContainer {
        let storageDirectory = URL.applicationSupportDirectory.appending(path: "MacCare", directoryHint: .isDirectory)
        return DependencyContainer(
            scanner: FileSystemScanner(),
            volumeInfo: VolumeInfoService(),
            locationRepository: BookmarkScanLocationRepository(
                storeURL: storageDirectory.appending(path: "scan-locations.json")
            ),
            summaryRepository: FileScanSummaryRepository(
                storeURL: storageDirectory.appending(path: "scan-summaries.json")
            ),
            folderPicker: OpenPanelFolderPicker()
        )
    }
}

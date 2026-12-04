import Foundation

/// Builds and owns the app's services. Tests construct it with fakes.
@MainActor
final class DependencyContainer {
    let scanner: any FileSystemScanning
    let volumeInfo: any VolumeInfoProviding
    let locationRepository: any ScanLocationRepository
    let summaryRepository: any ScanSummaryRepository
    let folderSnapshots: any FolderSnapshotRepository
    /// The Trash folder the Trash section lists and deletes from.
    let trashFolder: URL
    let historyRepository: any CleanupHistoryRepository
    let locationAccess: any LocationAccessProviding
    let directoryLister: any DirectoryListing
    let folderSizer: any FolderSizing
    let metadataReader: any FileMetadataReading
    let cleanupEngine: any FileCleaning
    let fileActions: any FileActionsPerforming
    let folderPicker: any FolderPicking
    let duplicateFinder: any DuplicateFinding
    let similarPhotoFinder: any SimilarPhotoFinding
    let runningApplications: any RunningApplicationsProviding
    let preferencesRepository: any PreferencesRepository
    let trashRestorer: any TrashRestoring
    let applicationInventory: any ApplicationInventorying
    let applicationLookup: any ApplicationLookup
    let notifier: any UserNotifying
    let loginItem: any LoginItemManaging
    let alertStore: any LowStorageAlertStoring
    let signatureChecker: any CodeSignatureChecking
    let protectionReader: any SystemProtectionReading
    let cloudStatusReader: any CloudStatusReading
    let cloudDownloadRemover: any CloudDownloadRemoving
    /// When downloads were added and last opened.
    let downloadUsage: any DownloadUsageReading
    /// The user's home folder, where cleanup rules look for caches, logs and developer files.
    let homeDirectory: URL

    init(
        scanner: any FileSystemScanning,
        volumeInfo: any VolumeInfoProviding,
        locationRepository: any ScanLocationRepository,
        summaryRepository: any ScanSummaryRepository,
        historyRepository: any CleanupHistoryRepository,
        locationAccess: any LocationAccessProviding,
        directoryLister: any DirectoryListing,
        folderSizer: any FolderSizing,
        metadataReader: any FileMetadataReading,
        cleanupEngine: any FileCleaning,
        fileActions: any FileActionsPerforming,
        folderPicker: any FolderPicking,
        duplicateFinder: any DuplicateFinding = DuplicateFinder(),
        similarPhotoFinder: any SimilarPhotoFinding = SimilarPhotoFinder(),
        runningApplications: any RunningApplicationsProviding = WorkspaceRunningApplications(),
        preferencesRepository: any PreferencesRepository = InMemoryPreferencesRepository(),
        trashRestorer: any TrashRestoring = TrashRestorer(),
        applicationInventory: any ApplicationInventorying = ApplicationInventory(),
        applicationLookup: any ApplicationLookup = WorkspaceApplicationLookup(),
        notifier: (any UserNotifying)? = nil,
        loginItem: (any LoginItemManaging)? = nil,
        alertStore: (any LowStorageAlertStoring)? = nil,
        folderSnapshots: (any FolderSnapshotRepository)? = nil,
        trashFolder: URL? = nil,
        signatureChecker: any CodeSignatureChecking = CodeSignatureChecker(),
        protectionReader: any SystemProtectionReading = SystemProtectionReader(),
        cloudStatusReader: any CloudStatusReading = CloudStatusReader(),
        cloudDownloadRemover: any CloudDownloadRemoving = CloudDownloadRemover(),
        downloadUsage: any DownloadUsageReading = SpotlightDownloadUsage(),
        homeDirectory: URL = SystemPaths.realHomeDirectory
    ) {
        self.scanner = scanner
        self.volumeInfo = volumeInfo
        self.locationRepository = locationRepository
        self.summaryRepository = summaryRepository
        self.historyRepository = historyRepository
        self.locationAccess = locationAccess
        self.directoryLister = directoryLister
        self.folderSizer = folderSizer
        self.metadataReader = metadataReader
        self.cleanupEngine = cleanupEngine
        self.fileActions = fileActions
        self.folderPicker = folderPicker
        self.duplicateFinder = duplicateFinder
        self.similarPhotoFinder = similarPhotoFinder
        self.runningApplications = runningApplications
        self.preferencesRepository = preferencesRepository
        self.trashRestorer = trashRestorer
        self.applicationInventory = applicationInventory
        self.applicationLookup = applicationLookup
        self.notifier = notifier ?? SilentNotifier()
        self.loginItem = loginItem ?? InMemoryLoginItem()
        self.alertStore = alertStore ?? InMemoryLowStorageAlertStore()
        self.folderSnapshots = folderSnapshots ?? InMemoryFolderSnapshotRepository()
        self.trashFolder = trashFolder ?? homeDirectory.appending(path: ".Trash", directoryHint: .isDirectory)
        self.signatureChecker = signatureChecker
        self.protectionReader = protectionReader
        self.cloudStatusReader = cloudStatusReader
        self.cloudDownloadRemover = cloudDownloadRemover
        self.downloadUsage = downloadUsage
        self.homeDirectory = homeDirectory
    }

    var scanLocationUseCase: ScanLocationUseCase {
        ScanLocationUseCase(scanner: scanner, access: locationAccess, summaries: summaryRepository, snapshots: folderSnapshots)
    }

    /// Production wiring. Data lives in Application Support, which resolves to the app's
    /// sandbox container (`~/Library/Containers/com.kabindra.MacCare/Data/Library/Application Support/MacCare`).
    static func live() -> DependencyContainer {
        let storageDirectory = URL.applicationSupportDirectory.appending(path: "MacCare", directoryHint: .isDirectory)
        let locations = BookmarkScanLocationRepository(storeURL: storageDirectory.appending(path: "scan-locations.json"))
        let history = FileCleanupHistoryRepository(storeURL: storageDirectory.appending(path: "cleanup-history.json"))
        let access = LocationAccessRegistry(repository: locations)
        let preferences = FilePreferencesRepository(storeURL: storageDirectory.appending(path: "preferences.json"))
        return DependencyContainer(
            scanner: FileSystemScanner(),
            volumeInfo: VolumeInfoService(),
            locationRepository: locations,
            summaryRepository: FileScanSummaryRepository(storeURL: storageDirectory.appending(path: "scan-summaries.json")),
            historyRepository: history,
            locationAccess: access,
            directoryLister: FileSystemBrowser(),
            folderSizer: FolderSizeCalculator(),
            metadataReader: FileMetadataService(),
            cleanupEngine: SafeCleanupEngine(
                trash: SystemTrash(), policy: PathSafetyPolicy(), history: history, access: access, protectedFolders: preferences
            ),
            fileActions: WorkspaceFileActions(),
            folderPicker: OpenPanelFolderPicker(),
            preferencesRepository: preferences,
            notifier: SystemNotifier(),
            loginItem: SystemLoginItem(),
            alertStore: UserDefaultsLowStorageAlertStore(),
            folderSnapshots: FileFolderSnapshotRepository(storeURL: storageDirectory.appending(path: "folder-snapshots.json"))
        )
    }
}

import AppKit
import Foundation
import Observation

/// Root of the app's shared state. Feature view models live here so their state (such as the
/// analyzer's drill-down position) survives switching between sidebar sections.
@Observable
@MainActor
final class AppState {
    var selection: SidebarItem? = .dashboard
    /// The welcome guide is open. It opens by itself until it's been finished or skipped once.
    var showsWelcome = false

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
    let monitoring: MonitoringModel
    /// What from MacCare's cleanups is still waiting in the Trash.
    let trash: TrashReminderModel
    /// Everything in the Trash, with Put Back and Delete.
    let trashBin: TrashViewModel
    /// How startup items and apps are signed, and macOS's own protections.
    let security: SecurityCheckViewModel
    /// Downloaded files safely in iCloud, whose downloads can be removed.
    let cloud: CloudDownloadsViewModel
    /// The Downloads folder, sorted into downloads that can probably go.
    let downloads: DownloadsViewModel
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
    /// File actions and selection for Security Check.
    let securityFiles: FileOperationsModel
    /// File actions and selection for Downloads.
    let downloadsFiles: FileOperationsModel

    /// Every feature's file operations, for keeping selections consistent.
    private var allOperations: [FileOperationsModel] {
        [analyzerFiles, browserFiles, largeFilesFiles, duplicatesFiles, junkFiles, developerFiles, applicationsFiles, diagnosticsFiles, smartCareFiles, similarPhotosFiles, securityFiles, downloadsFiles]
    }

    /// Features whose selections refer to the current scan result.
    private var scanResultOperations: [FileOperationsModel] {
        [analyzerFiles, largeFilesFiles, duplicatesFiles, junkFiles, developerFiles, diagnosticsFiles, smartCareFiles, similarPhotosFiles, downloadsFiles]
    }

    @ObservationIgnored private var didBootstrap = false
    /// Opens a new main window. Set by views, which are the only place SwiftUI offers it.
    @ObservationIgnored var openMainWindowAction: (() -> Void)?
    /// The automatic scan running now, which reports what it found when it finishes.
    @ObservationIgnored private var automaticScanTask: Task<Void, Never>?
    /// When an automatic scan last started, and of which folder. The next one waits a full interval
    /// after it, so a scan you stop, or one that fails, isn't started again on every check.
    @ObservationIgnored private(set) var lastAutomaticScanAttempt: (locationID: UUID, date: Date)?
    private let homeDirectory: URL
    private let fileActions: any FileActionsPerforming

    /// The scene identifier of the main window.
    static let mainWindowID = "main"

    init(container: DependencyContainer) {
        let errors = ErrorCenter()
        self.errors = errors
        homeDirectory = container.homeDirectory
        fileActions = container.fileActions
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
            snapshots: container.folderSnapshots,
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
        securityFiles = makeOperations(.securityCheck)
        downloadsFiles = makeOperations(.downloads)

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

        monitoring = MonitoringModel(
            volumeInfo: container.volumeInfo, notifier: container.notifier,
            loginItem: container.loginItem, alertStore: container.alertStore
        )
        trash = TrashReminderModel(history: container.historyRepository, restorer: container.trashRestorer, actions: container.fileActions)
        trashBin = TrashViewModel(
            service: TrashFolderService(trashFolder: container.trashFolder, sizer: container.folderSizer),
            history: history,
            actions: container.fileActions
        )
        cloud = CloudDownloadsViewModel(
            reader: container.cloudStatusReader,
            remover: container.cloudDownloadRemover,
            actions: container.fileActions
        )
        downloads = DownloadsViewModel(
            inventory: container.applicationInventory,
            usage: container.downloadUsage,
            homeDirectory: container.homeDirectory
        )
        security = SecurityCheckViewModel(
            inventory: container.applicationInventory,
            checker: container.signatureChecker,
            protectionReader: container.protectionReader,
            homeDirectory: container.homeDirectory
        )

        duplicatesFiles.adviser = { [weak self] in self?.duplicates.advice(for: $0) ?? .none }
        junkFiles.adviser = { [weak self] in self?.junk.advice(for: $0) ?? .none }
        developerFiles.adviser = { [weak self] in self?.developer.advice(for: $0) ?? .none }
        applicationsFiles.adviser = { [weak self] in self?.applications.advice(for: $0) ?? .none }
        diagnosticsFiles.adviser = { [weak self] in self?.diagnostics.advice(for: $0) ?? .none }
        smartCareFiles.adviser = { [weak self] in self?.smartCare.advice(for: $0) ?? .none }
        similarPhotosFiles.adviser = { [weak self] in self?.similarPhotos.advice(for: $0) ?? .none }
        securityFiles.adviser = { [weak self] in self?.security.advice(for: $0) ?? .none }
        downloadsFiles.adviser = { [weak self] in self?.downloads.advice(for: $0) ?? .none }

        for operations in allOperations {
            operations.onItemsTrashed = { [weak self] in self?.itemsMovedToTrash($0) }
        }

        let locations = locations
        let settings = settings
        applications.grantedRoots = { await locations.openAllAccess() }
        security.grantedRoots = { await locations.openAllAccess() }
        cloud.grantedRoots = { await locations.openAllAccess() }
        cloud.protectedFolders = { settings.preferences.protectedFolders }
        history.grantedRoots = { await locations.openAllAccess() }
        history.protectedFolders = { settings.preferences.protectedFolders }
        history.onHistoryChanged = { [weak self] in
            Task {
                await self?.dashboard.loadCleanupActivity()
                await self?.trash.refresh()
                await self?.trashBin.reloadIfLoaded()
            }
        }
        history.onItemsRestored = { [weak self] in self?.browser.itemsWereRestored($0) }
        settings.onChange = { [weak self] old in self?.settingsChanged(from: old) }
        monitoring.preferences = { settings.preferences }
        monitoring.scanConditions = { [weak self] in
            self?.automaticScanConditions($0) ?? AutomaticScanConditions(
                frequency: .never, location: nil, isLocationAvailable: false, lastScan: nil,
                isScanning: false, isAppActive: true, hasCheckedItems: false, isBusy: false
            )
        }
        monitoring.startAutomaticScan = { [weak self] in self?.startAutomaticScan(of: $0) }
        monitoring.trashReminder = { [weak self] in self?.trash.reminder }
        trashBin.onItemsDeleted = { [weak self] _ in
            Task { await self?.trash.refresh() }
        }
        container.notifier.onOpen = { [weak self] destination in self?.open(destination: destination) }

        scan.announce = Announcer.announce
        duplicates.announce = Announcer.announce
        similarPhotos.announce = Announcer.announce
        trashBin.announce = Announcer.announce
        cloud.announce = Announcer.announce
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
        showsWelcome = !settings.preferences.hasSeenWelcome
        await scan.loadSummaries()
        await dashboard.loadCleanupActivity()
        analyzer.ensureSelection(in: locations.locations)
        browser.ensureSelection(in: locations.locations)
        await trash.refresh()
        await monitoring.refreshPermission()
        monitoring.refreshLoginItem()
        monitoring.start()
        // You empty the Trash in Finder, so check again whenever you come back to MacCare.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.trash.refreshIfStale() }
            }
        }
        (monitoring.notifier as? SystemNotifier)?.deliverPendingOpen()
    }

    // MARK: - Windows and notifications

    /// Brings the main window to the front, opening it if it was closed.
    func showMainWindow() {
        // A hidden app's windows aren't visible, so unhide first or a second window would open.
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
        let window = NSApp.windows.first {
            $0.identifier?.rawValue.hasPrefix(Self.mainWindowID) == true && ($0.isVisible || $0.isMiniaturized)
        }
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowAction?()
        }
    }

    /// Shows a section of the main window, as when you click a notification.
    func open(destination: String?) {
        if let item = destination.flatMap(SidebarItem.init(rawValue:)) {
            selection = item
        }
        showMainWindow()
    }

    // MARK: - Automatic scans

    /// What stands in the way of an automatic scan. A new scan clears every checkbox and replaces
    /// the result you may be looking at, so it waits until MacCare is in the background, nothing
    /// is checked, and nothing else is running.
    func automaticScanConditions(_ preferences: UserPreferences) -> AutomaticScanConditions {
        let location = locations.location(id: preferences.automaticScanLocationID)
        let isBusy = allOperations.contains { $0.isCleanupRunning }
            || duplicates.isSearching || similarPhotos.isSearching || history.isRestoring || cloud.isRemoving
            || automaticScanTask != nil
        return AutomaticScanConditions(
            frequency: preferences.automaticScanFrequency,
            location: location,
            isLocationAvailable: location.map { locations.unavailable[$0.id] == nil } ?? false,
            lastScan: location.flatMap { location in
                scan.recentSummaries.first { $0.locationID == location.id }?.scannedAt
            },
            isScanning: scan.isScanning,
            isAppActive: NSApp.isActive,
            hasCheckedItems: scanResultOperations.contains { !$0.selection.isEmpty } || !cloud.checkedFiles.isEmpty,
            isBusy: isBusy,
            lastAttempt: lastAutomaticScanAttempt.flatMap { $0.locationID == location?.id ? $0.date : nil },
            lastSearchResults: [duplicates.resultsDate, similarPhotos.resultsDate].compactMap { $0 }.max()
        )
    }

    /// Scans a location in the background, then reports what Smart Care found.
    private func startAutomaticScan(of location: ScanLocation) {
        guard !scan.isScanning else { return }
        lastAutomaticScanAttempt = (location.id, Date())
        startScan(of: location, showAnalyzer: false)
        automaticScanTask = Task { [weak self] in
            guard let self else { return }
            defer { self.automaticScanTask = nil }
            await self.scan.waitForCurrentScan()
            guard case .completed(let scanned, let result) = self.scan.phase, scanned.id == location.id,
                  self.settings.preferences.notifyAfterAutomaticScan else { return }
            let report = try? await SmartCareReport.build(result: result, homeDirectory: self.homeDirectory)
            let comparison = self.scan.latestComparison.flatMap { $0.scanID == result.id ? $0 : nil }
            await self.monitoring.notifier.post(.automaticScanFinished(location: location.displayName, report: report, comparison: comparison))
        }
    }

    /// Waits for the automatic scan and its notification. Used by tests.
    func waitForAutomaticScan() async {
        await automaticScanTask?.value
    }

    /// Starts scanning a location. A new scan starts a new selection session in every feature
    /// that works from scan results. By default the Storage Analyzer is shown; features with their
    /// own scan progress (such as Large & Old Files) pass `showAnalyzer: false` to stay put.
    /// Closes the welcome guide, so it doesn't open by itself again.
    func finishWelcome() {
        showsWelcome = false
        if !settings.preferences.hasSeenWelcome {
            settings.update { $0.hasSeenWelcome = true }
        }
    }

    func startScan(of location: ScanLocation, showAnalyzer: Bool = true) {
        guard !scan.isScanning else { return }
        analyzer.selectedLocationID = location.id
        if showAnalyzer { selection = .storageAnalyzer }
        for operations in scanResultOperations {
            operations.selection.clear()
        }
        duplicates.reset()
        similarPhotos.reset()
        cloud.reset()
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

    /// Whether a change from the scan comparison can open in the Storage Analyzer. Only the latest
    /// result is kept in memory, so after relaunching, changes open in Finder instead.
    func canShowInAnalyzer(_ comparison: ScanComparison) -> Bool {
        if case .completed(_, let result) = scan.phase { return result.id == comparison.scanID }
        return false
    }

    /// Opens a folder from the scan comparison in the Storage Analyzer, or the nearest folder above
    /// it that's still there.
    func showInAnalyzer(_ change: ScanComparison.Change, of comparison: ScanComparison) {
        guard case .completed(let location, let result) = scan.phase, result.id == comparison.scanID else { return }
        analyzer.selectedLocationID = location.id
        analyzer.displayMode = .list
        analyzer.openFolder(relativePath: change.path, in: result)
        selection = .storageAnalyzer
    }

    /// Shows a folder from the scan comparison in Finder, or the nearest folder above it that's
    /// still there.
    func showInFinder(_ change: ScanComparison.Change, of comparison: ScanComparison) {
        guard let summary = scan.lastSummary, summary.id == comparison.scanID else { return }
        let root = URL(filePath: summary.rootPath, directoryHint: .isDirectory)
        var url = root.appending(path: change.path, directoryHint: .isDirectory)
        while url.path.count > root.path.count, !FileManager.default.fileExists(atPath: url.path) {
            url = url.deletingLastPathComponent()
        }
        fileActions.revealInFinder([url])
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
        security.itemsWereRemoved(paths)
        cloud.itemsWereRemoved(paths)
        Task {
            await dashboard.loadCleanupActivity()
            await history.load()
            await trash.refresh()
            await trashBin.reloadIfLoaded()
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
        if new.needsNotifications && !old.needsNotifications {
            Task { await monitoring.requestPermissionIfNeeded() }
        }
        if new.lowStorageAlert != old.lowStorageAlert
            || new.automaticScanFrequency != old.automaticScanFrequency
            || new.automaticScanLocationID != old.automaticScanLocationID {
            Task { await monitoring.check() }
        }
    }
}

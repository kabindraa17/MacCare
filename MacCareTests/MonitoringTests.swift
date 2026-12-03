import Foundation
import Testing
@testable import MacCare

private let gigabyte: Int64 = 1_000_000_000
private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// A 500 GB disk with `free` bytes available.
private func volume(free: Int64) -> VolumeInfo {
    VolumeInfo(name: "Macintosh HD", formatDescription: nil, totalCapacity: 500 * gigabyte, availableCapacity: free, availableForImportantUsage: free)
}

private func location(_ name: String = "Home") -> ScanLocation {
    ScanLocation(id: UUID(), displayName: name, path: "/Users/test/\(name)", bookmarkData: Data(), addedAt: start)
}

/// Conditions where a daily scan of `location` would start, last scanned two days ago.
private func readyConditions(_ location: ScanLocation) -> AutomaticScanConditions {
    AutomaticScanConditions(
        frequency: .daily, location: location, isLocationAvailable: true,
        lastScan: start.addingTimeInterval(-2 * 86_400), isScanning: false,
        isAppActive: false, hasCheckedItems: false, isBusy: false
    )
}

/// Holds a tracker by reference, since `#expect` can't call mutating methods.
private final class AlertTracker {
    private var tracker = LowStorageAlertTracker()

    func shouldAlert(level: HealthLevel, setting: LowStorageAlert, canNotify: Bool = true, now: Date) -> Bool {
        tracker.shouldAlert(level: level, setting: setting, canNotify: canNotify, now: now)
    }
}

@Suite("Low storage alerts")
struct LowStorageAlertTests {
    @Test func alertsOnceWhenStorageRunsLow() {
        let tracker = AlertTracker()
        #expect(!tracker.shouldAlert(level: .notice, setting: .runningLow, now: start))
        #expect(tracker.shouldAlert(level: .warning, setting: .runningLow, now: start))
        #expect(!tracker.shouldAlert(level: .warning, setting: .runningLow, now: start.addingTimeInterval(3 * 86_400)), "Staying low isn't news")
    }

    @Test func alertsAgainWhenItGetsWorse() {
        let tracker = AlertTracker()
        #expect(tracker.shouldAlert(level: .warning, setting: .runningLow, now: start))
        #expect(!tracker.shouldAlert(level: .critical, setting: .runningLow, now: start.addingTimeInterval(600)), "Never more than one an hour")
        #expect(tracker.shouldAlert(level: .critical, setting: .runningLow, now: start.addingTimeInterval(3_600)))
    }

    @Test func remindsDailyWhileAlmostFull() {
        let tracker = AlertTracker()
        #expect(tracker.shouldAlert(level: .critical, setting: .almostFull, now: start))
        #expect(!tracker.shouldAlert(level: .critical, setting: .almostFull, now: start.addingTimeInterval(12 * 3_600)))
        #expect(tracker.shouldAlert(level: .critical, setting: .almostFull, now: start.addingTimeInterval(86_400)))
    }

    @Test func hoveringBetweenLevelsAlertsOnlyOnce() {
        let tracker = AlertTracker()
        #expect(tracker.shouldAlert(level: .critical, setting: .runningLow, now: start))
        for hour in 1..<20 {
            let level: HealthLevel = hour.isMultiple(of: 2) ? .critical : .warning
            #expect(!tracker.shouldAlert(level: level, setting: .runningLow, now: start.addingTimeInterval(Double(hour) * 3_600)))
        }
    }

    @Test func recoveringRearmsTheAlert() {
        let tracker = AlertTracker()
        #expect(tracker.shouldAlert(level: .warning, setting: .runningLow, now: start))
        #expect(!tracker.shouldAlert(level: .good, setting: .runningLow, now: start.addingTimeInterval(7_200)))
        #expect(tracker.shouldAlert(level: .warning, setting: .runningLow, now: start.addingTimeInterval(10_800)))
    }

    @Test func anAlertThatCantBeShownIsntRecorded() {
        let tracker = AlertTracker()
        #expect(!tracker.shouldAlert(level: .warning, setting: .runningLow, canNotify: false, now: start))
        #expect(tracker.shouldAlert(level: .warning, setting: .runningLow, now: start.addingTimeInterval(60)), "Sent once notifications are allowed")
    }

    @Test func survivesBeingSaved() throws {
        var tracker = LowStorageAlertTracker()
        let alerted = tracker.shouldAlert(level: .critical, setting: .runningLow, now: start)
        #expect(alerted)
        let decoded = try JSONDecoder().decode(LowStorageAlertTracker.self, from: JSONEncoder().encode(tracker))
        #expect(decoded == tracker)
    }

    @Test func respectsTheChosenLevel() {
        let tracker = AlertTracker()
        #expect(!tracker.shouldAlert(level: .warning, setting: .almostFull, now: start))
        #expect(!tracker.shouldAlert(level: .critical, setting: .off, now: start))
        #expect(tracker.shouldAlert(level: .critical, setting: .almostFull, now: start))
    }
}

@Suite("Automatic scans")
struct AutomaticScanTests {
    @Test func dueDates() {
        #expect(AutomaticScanFrequency.never.nextScan(after: start) == nil)
        #expect(AutomaticScanFrequency.daily.nextScan(after: start) == start.addingTimeInterval(86_400))
        #expect(AutomaticScanFrequency.weekly.nextScan(after: start) == start.addingTimeInterval(7 * 86_400))
        #expect(AutomaticScanFrequency.daily.nextScan(after: nil) == .distantPast, "A folder never scanned is due at once")
    }

    @Test func startsWhenDueAndNothingStandsInTheWay() {
        #expect(readyConditions(location()).blocker(now: start) == nil)
    }

    @Test func waitsForTheRightMoment() {
        let ready = readyConditions(location())
        func blocker(_ change: (inout AutomaticScanConditions) -> Void) -> AutomaticScanBlocker? {
            var conditions = ready
            change(&conditions)
            return conditions.blocker(now: start)
        }
        #expect(blocker { $0.frequency = .never } == .off)
        #expect(blocker { $0.location = nil } == .noLocation)
        #expect(blocker { $0.isLocationAvailable = false } == .locationUnavailable)
        #expect(blocker { $0.lastScan = start.addingTimeInterval(-3_600) } == .notDue(start.addingTimeInterval(86_400 - 3_600)))
        #expect(blocker { $0.isScanning = true } == .scanning)
        #expect(blocker { $0.isAppActive = true } == .appInUse)
        #expect(blocker { $0.hasCheckedItems = true } == .itemsChecked)
        #expect(blocker { $0.lastSearchResults = start.addingTimeInterval(-3_600) } == .recentResults)
        #expect(blocker { $0.isBusy = true } == .busy)
    }

    @Test func aStoppedOrFailedScanWaitsAFullInterval() {
        var conditions = readyConditions(location())
        conditions.lastAttempt = start.addingTimeInterval(-600)
        #expect(conditions.blocker(now: start) == .notDue(start.addingTimeInterval(86_400 - 600)))
        #expect(conditions.blocker(now: start.addingTimeInterval(86_400)) == nil)
    }

    @Test func searchResultsHoldScansForADayOnly() {
        var conditions = readyConditions(location())
        conditions.lastSearchResults = start.addingTimeInterval(-23 * 3_600)
        #expect(conditions.blocker(now: start) == .recentResults)
        conditions.lastSearchResults = start.addingTimeInterval(-25 * 3_600)
        #expect(conditions.blocker(now: start) == nil, "Old results never block scans for good")
    }

    @Test func aScanThatIsntDueNeverWaitsOnTheApp() {
        var conditions = readyConditions(location())
        conditions.lastScan = start
        conditions.isAppActive = true
        conditions.hasCheckedItems = true
        #expect(conditions.blocker(now: start) == .notDue(start.addingTimeInterval(86_400)))
    }
}

@Suite("Notification text")
struct AppNotificationTests {
    @Test func lowStorageNamesTheFreeSpace() {
        let notification = AppNotification.lowStorage(StorageHealth.evaluate(volume(free: 3 * gigabyte)))
        #expect(notification.title == "Your Startup Disk Is Almost Full")
        #expect(notification.body.contains(Int64(3 * gigabyte).formattedBytes))
        #expect(notification.destination == SidebarItem.smartCare.rawValue)
    }

    @Test func automaticScanWithoutAReport() {
        let notification = AppNotification.automaticScanFinished(location: "Home", report: nil)
        #expect(notification.title == "Scan of Home Finished")
        #expect(notification.destination == SidebarItem.smartCare.rawValue)
    }
}

@Suite("Monitoring preferences")
struct MonitoringPreferencesTests {
    @Test func olderSettingsFilesGetDefaults() throws {
        let old = #"{"appearance":"dark","includeHiddenFiles":false}"#
        let preferences = try JSONDecoder().decode(UserPreferences.self, from: Data(old.utf8))
        #expect(preferences.appearance == .dark)
        #expect(preferences.showInMenuBar)
        #expect(preferences.lowStorageAlert == .off)
        #expect(preferences.automaticScanFrequency == .never)
        #expect(preferences.automaticScanLocationID == nil)
        #expect(preferences.notifyAfterAutomaticScan)
        #expect(!preferences.needsNotifications)
    }

    @Test func roundTrips() throws {
        var preferences = UserPreferences()
        preferences.showInMenuBar = false
        preferences.lowStorageAlert = .almostFull
        preferences.automaticScanFrequency = .weekly
        preferences.automaticScanLocationID = UUID()
        preferences.notifyAfterAutomaticScan = false
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(preferences))
        #expect(decoded == preferences)
    }

    @Test func notificationsAreNeededOnlyWhenSomethingSendsThem() {
        var preferences = UserPreferences()
        preferences.automaticScanFrequency = .daily
        #expect(preferences.needsNotifications)
        preferences.notifyAfterAutomaticScan = false
        #expect(!preferences.needsNotifications)
        preferences.lowStorageAlert = .runningLow
        #expect(preferences.needsNotifications)
    }
}

@Suite("MonitoringModel")
@MainActor
struct MonitoringModelTests {
    private func makeModel(
        free: Int64, preferences: UserPreferences, alertStore: InMemoryLowStorageAlertStore = InMemoryLowStorageAlertStore()
    ) -> (MonitoringModel, SilentNotifier) {
        let notifier = SilentNotifier()
        let model = MonitoringModel(
            volumeInfo: FixedVolumeInfo(info: volume(free: free)), notifier: notifier,
            loginItem: InMemoryLoginItem(), alertStore: alertStore
        )
        model.preferences = { preferences }
        return (model, notifier)
    }

    @Test func notifiesOnceWhenStorageIsLow() async {
        var preferences = UserPreferences()
        preferences.lowStorageAlert = .runningLow
        let (model, notifier) = makeModel(free: 40 * gigabyte, preferences: preferences)

        await model.check(now: start)
        await model.check(now: start.addingTimeInterval(300))

        #expect(model.health?.level == .warning)
        #expect(notifier.posted.map(\.identifier) == ["lowStorage"])
    }

    @Test func theFirstAlertWaitsForPermission() async {
        var preferences = UserPreferences()
        preferences.lowStorageAlert = .runningLow
        let (model, notifier) = makeModel(free: 40 * gigabyte, preferences: preferences)
        notifier.currentPermission = .notDetermined

        await model.check(now: start)
        #expect(notifier.posted.isEmpty)

        // You click Allow.
        notifier.currentPermission = .allowed
        await model.check(now: start.addingTimeInterval(300))
        #expect(notifier.posted.map(\.identifier) == ["lowStorage"])
    }

    @Test func relaunchingDoesntRepeatTheAlert() async {
        var preferences = UserPreferences()
        preferences.lowStorageAlert = .runningLow
        let store = InMemoryLowStorageAlertStore()
        let (first, firstNotifier) = makeModel(free: 40 * gigabyte, preferences: preferences, alertStore: store)
        await first.check(now: start)
        #expect(firstNotifier.posted.count == 1)

        let (second, secondNotifier) = makeModel(free: 40 * gigabyte, preferences: preferences, alertStore: store)
        await second.check(now: start.addingTimeInterval(7_200))
        #expect(secondNotifier.posted.isEmpty, "The level was already reported before MacCare quit")
    }

    @Test func savesTheTrackerInUserDefaults() throws {
        let suite = "MacCareTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsLowStorageAlertStore(defaults: defaults)
        #expect(store.load() == nil)

        var tracker = LowStorageAlertTracker()
        _ = tracker.shouldAlert(level: .warning, setting: .runningLow, now: start)
        store.save(tracker)
        #expect(UserDefaultsLowStorageAlertStore(defaults: defaults).load() == tracker)
    }

    @Test func staysQuietWhenAlertsAreOff() async {
        let (model, notifier) = makeModel(free: 2 * gigabyte, preferences: UserPreferences())
        await model.check(now: start)
        #expect(model.health?.level == .critical)
        #expect(notifier.posted.isEmpty)
    }

    @Test func startsAnAutomaticScanWhenOneIsDue() async {
        let (model, _) = makeModel(free: 200 * gigabyte, preferences: UserPreferences())
        let home = location()
        var started: [UUID] = []
        model.scanConditions = { _ in readyConditions(home) }
        model.startAutomaticScan = { started.append($0.id) }

        await model.check(now: start)
        #expect(started == [home.id])
        #expect(model.automaticScanStatus == nil)

        model.scanConditions = { _ in
            var conditions = readyConditions(home)
            conditions.hasCheckedItems = true
            return conditions
        }
        await model.check(now: start)
        #expect(started == [home.id], "Never clears checkboxes you set")
        #expect(model.automaticScanStatus == .itemsChecked)
    }

    @Test func asksForPermissionOnlyOnce() async {
        let (model, notifier) = makeModel(free: 200 * gigabyte, preferences: UserPreferences())
        notifier.currentPermission = .denied
        await model.requestPermissionIfNeeded()
        #expect(model.notificationPermission == .denied)
    }

    @Test func turnsOpeningAtLoginOnAndOff() throws {
        let model = MonitoringModel(volumeInfo: FixedVolumeInfo(info: volume(free: 200 * gigabyte)), notifier: SilentNotifier(), loginItem: InMemoryLoginItem())
        #expect(model.loginItemStatus == .disabled)
        try model.setOpensAtLogin(true)
        #expect(model.loginItemStatus == .enabled)
        try model.setOpensAtLogin(false)
        #expect(model.loginItemStatus == .disabled)
    }
}

// MARK: - Automatic scans in the app

private actor FixedLocationRepository: ScanLocationRepository {
    let locations: [ScanLocation]
    init(_ locations: [ScanLocation]) { self.locations = locations }
    func loadLocations() -> [ScanLocation] { locations }
    func addLocation(for url: URL) -> ScanLocation { locations[0] }
    func removeLocation(id: UUID) {}
    func beginAccess(to location: ScanLocation) -> SecurityScopedAccess {
        SecurityScopedAccess(url: URL(filePath: location.path, directoryHint: .isDirectory))
    }
}

private actor MemorySummaryRepository: ScanSummaryRepository {
    private var saved: [ScanSummary] = []
    func loadRecent() -> [ScanSummary] { saved }
    func save(_ summary: ScanSummary) { saved.insert(summary, at: 0) }
}

private struct NoFolderPicker: FolderPicking {
    func pickFolders(prompt: String, message: String, startingAt directory: URL?) async -> [URL] { [] }
}

/// Scans nothing until cancelled, like a long scan you stop from the menu bar.
private struct EndlessScanner: FileSystemScanning {
    func scan(root: URL, options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Runs automatic scans through the whole app: `AppState` starts the scan, waits for it, builds
/// the Smart Care report and posts the notification. Everything happens in a temporary folder
/// that stands in for the home folder.
@Suite("Automatic scans in the app")
@MainActor
struct AutomaticScanFlowTests {
    let home: TemporaryDirectory
    let location: ScanLocation

    init() throws {
        home = try TemporaryDirectory()
        // A cache Smart Care rates Safe, and a document it leaves alone.
        try home.makeFile("Library/Caches/com.example.Editor/cache.db", size: 40_000)
        try home.makeFile("Documents/Notes.txt", size: 2_000)
        location = ScanLocation(id: UUID(), displayName: "Home", path: home.url.path, bookmarkData: Data(), addedAt: Date())
    }

    private func makeApp(
        preferences: UserPreferences = UserPreferences(),
        scanner: any FileSystemScanning = FileSystemScanner()
    ) async -> (AppState, SilentNotifier) {
        let notifier = SilentNotifier()
        let access = FixedLocationAccess(root: home.url)
        let history = InMemoryHistory()
        let preferencesRepository = InMemoryPreferencesRepository(preferences)
        let container = DependencyContainer(
            scanner: scanner,
            volumeInfo: FixedVolumeInfo(info: volume(free: 200 * gigabyte)),
            locationRepository: FixedLocationRepository([location]),
            summaryRepository: MemorySummaryRepository(),
            historyRepository: history,
            locationAccess: access,
            directoryLister: FileSystemBrowser(),
            folderSizer: FolderSizeCalculator(),
            metadataReader: FileMetadataService(),
            cleanupEngine: SafeCleanupEngine(
                trash: FakeTrash(trashDirectory: home.path(".Trash")), policy: PathSafetyPolicy(),
                history: history, access: access, protectedFolders: preferencesRepository
            ),
            fileActions: RecordingFileActions(),
            folderPicker: NoFolderPicker(),
            runningApplications: FakeRunningApplications(),
            preferencesRepository: preferencesRepository,
            notifier: notifier,
            homeDirectory: home.url
        )
        let app = AppState(container: container)
        await app.settings.load()
        return (app, notifier)
    }

    @Test func reportsWhatSmartCareFound() async throws {
        let (app, notifier) = await makeApp()

        app.monitoring.startAutomaticScan(location)
        #expect(app.scan.isScanning)
        await app.waitForAutomaticScan()

        guard case .completed(let scanned, let result) = app.scan.phase else {
            Issue.record("Expected a completed scan, got \(app.scan.phase)")
            return
        }
        #expect(scanned.id == location.id)
        let report = try await SmartCareReport.build(result: result, homeDirectory: home.url)
        #expect(report.recommendedBytes > 0, "The cache should be rated Safe")
        #expect(notifier.posted == [.automaticScanFinished(location: "Home", report: report)])
        #expect(notifier.posted.first?.body.contains("safe to remove") == true)
        #expect(notifier.posted.first?.destination == SidebarItem.smartCare.rawValue)
    }

    @Test func staysInTheBackground() async {
        let (app, _) = await makeApp()
        let before = app.selection

        app.monitoring.startAutomaticScan(location)
        await app.waitForAutomaticScan()

        #expect(app.selection == before, "An automatic scan never switches to the Storage Analyzer")
    }

    @Test func staysQuietWhenNotificationsAreOff() async {
        var preferences = UserPreferences()
        preferences.notifyAfterAutomaticScan = false
        let (app, notifier) = await makeApp(preferences: preferences)

        app.monitoring.startAutomaticScan(location)
        await app.waitForAutomaticScan()

        guard case .completed = app.scan.phase else {
            Issue.record("Expected a completed scan, got \(app.scan.phase)")
            return
        }
        #expect(notifier.posted.isEmpty)
    }

    @Test func stoppedScanSendsNothing() async {
        let (app, notifier) = await makeApp(scanner: EndlessScanner())

        app.monitoring.startAutomaticScan(location)
        #expect(app.scan.isScanning)
        app.scan.cancel()
        await app.waitForAutomaticScan()

        guard case .cancelled = app.scan.phase else {
            Issue.record("Expected a cancelled scan, got \(app.scan.phase)")
            return
        }
        #expect(notifier.posted.isEmpty)

        // The stopped scan isn't started again on the next check.
        var preferences = UserPreferences()
        preferences.automaticScanFrequency = .daily
        preferences.automaticScanLocationID = location.id
        await app.locations.load()
        let conditions = app.automaticScanConditions(preferences)
        #expect(conditions.lastAttempt != nil)
        guard case .notDue = conditions.blocker(now: Date()) else {
            Issue.record("A stopped scan should wait a full day, got \(String(describing: conditions.blocker(now: Date())))")
            return
        }
    }
}

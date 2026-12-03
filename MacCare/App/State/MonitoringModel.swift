import AppKit
import Foundation
import Observation
import os

/// Watches the startup disk while MacCare runs, sends low-storage notifications, and starts
/// automatic scans when they're due. Also manages notification permission and the login item.
///
/// Everything happens only while MacCare is open. Keeping it in the menu bar, and opening it
/// at login, keeps it watching after you close the window.
@Observable
@MainActor
final class MonitoringModel {
    /// How often the disk is checked.
    static let checkInterval: Duration = .seconds(300)

    private(set) var volume: VolumeInfo?
    private(set) var health: StorageHealth?
    private(set) var lastCheck: Date?
    private(set) var notificationPermission: NotificationPermission = .notDetermined
    private(set) var loginItemStatus: LoginItemStatus = .disabled
    /// Why an automatic scan isn't running. `nil` right after one starts.
    private(set) var automaticScanStatus: AutomaticScanBlocker? = .off

    /// The current settings.
    @ObservationIgnored var preferences: () -> UserPreferences = { UserPreferences() }
    /// What the app is doing, for deciding whether an automatic scan may start now.
    @ObservationIgnored var scanConditions: (UserPreferences) -> AutomaticScanConditions = { _ in
        AutomaticScanConditions(frequency: .never, location: nil, isLocationAvailable: false, lastScan: nil, isScanning: false, isAppActive: true, hasCheckedItems: false, isBusy: false)
    }
    /// Starts an automatic scan of a location.
    @ObservationIgnored var startAutomaticScan: (ScanLocation) -> Void = { _ in }
    /// What from MacCare's cleanups is still in the Trash, mentioned when storage runs low.
    @ObservationIgnored var trashReminder: () -> TrashReminder? = { nil }

    let notifier: any UserNotifying
    private let volumeInfo: any VolumeInfoProviding
    private let loginItem: any LoginItemManaging
    private let alertStore: any LowStorageAlertStoring
    @ObservationIgnored private var tracker: LowStorageAlertTracker
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    init(
        volumeInfo: any VolumeInfoProviding,
        notifier: any UserNotifying,
        loginItem: any LoginItemManaging,
        alertStore: any LowStorageAlertStoring = InMemoryLowStorageAlertStore()
    ) {
        self.volumeInfo = volumeInfo
        self.notifier = notifier
        self.loginItem = loginItem
        self.alertStore = alertStore
        tracker = alertStore.load() ?? LowStorageAlertTracker()
        loginItemStatus = loginItem.status
    }

    /// Checks now, every few minutes, when the Mac wakes, and when you switch away from MacCare
    /// (when a waiting automatic scan may start), until `stop()`.
    func start() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: Self.checkInterval)
            }
        }
        let triggers: [(NotificationCenter, Notification.Name)] = [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
            (.default, NSApplication.didResignActiveNotification),
        ]
        observers = triggers.map { center, name in
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Task { await self.check() }
                }
            }
            return (center, token)
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        for (center, token) in observers {
            center.removeObserver(token)
        }
        observers = []
    }

    /// Reads the startup disk's free space, notifies if it's low, and starts an automatic scan if
    /// one is due and nothing stands in the way.
    func check(now: Date = Date()) async {
        let preferences = preferences()
        refreshVolume(now: now)
        if let health {
            // Only record an alert that can be shown, so one sent while permission is still being
            // asked for isn't lost.
            let canNotify = await notifier.permission() == .allowed
            let before = tracker
            let shouldAlert = tracker.shouldAlert(level: health.level, setting: preferences.lowStorageAlert, canNotify: canNotify, now: now)
            if tracker != before { alertStore.save(tracker) }
            if shouldAlert {
                await notifier.post(.lowStorage(health, trash: trashReminder()))
            }
        }

        let conditions = scanConditions(preferences)
        let blocker = conditions.blocker(now: now)
        automaticScanStatus = blocker
        if blocker == nil, let location = conditions.location {
            Logger.app.info("Starting an automatic scan")
            startAutomaticScan(location)
        }
    }

    /// Reads the startup disk's free space without notifying, as when the menu bar opens.
    func refreshVolume(now: Date = Date()) {
        do {
            let info = try volumeInfo.volumeInfo(for: SystemPaths.startupVolume)
            volume = info
            health = StorageHealth.evaluate(info)
        } catch {
            Logger.app.error("Reading startup disk capacity failed: \(error.localizedDescription, privacy: .public)")
            volume = nil
            health = nil
        }
        lastCheck = now
    }

    // MARK: - Notifications

    func refreshPermission() async {
        notificationPermission = await notifier.permission()
    }

    /// Asks for notification permission the first time a setting needs it.
    func requestPermissionIfNeeded() async {
        if await notifier.permission() == .notDetermined {
            _ = await notifier.requestPermission()
        }
        await refreshPermission()
    }

    // MARK: - Login item

    func refreshLoginItem() {
        loginItemStatus = loginItem.status
    }

    /// Turns opening at login on or off. Throws if macOS refuses.
    func setOpensAtLogin(_ enabled: Bool) throws {
        defer { refreshLoginItem() }
        try loginItem.setEnabled(enabled)
    }

    func openLoginItemsSettings() {
        loginItem.openSystemSettings()
    }
}

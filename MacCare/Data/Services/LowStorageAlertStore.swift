import Foundation

/// Keeps the low-storage alert tracker between launches, so opening MacCare again never repeats an
/// alert for a level it already reported.
protocol LowStorageAlertStoring: Sendable {
    func load() -> LowStorageAlertTracker?
    func save(_ tracker: LowStorageAlertTracker)
}

/// Saves the tracker in the app's user defaults. It's alert state, not a setting, so it isn't part
/// of the preferences file and Restore Default Settings leaves it alone.
struct UserDefaultsLowStorageAlertStore: LowStorageAlertStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "lowStorageAlertTracker") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> LowStorageAlertTracker? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(LowStorageAlertTracker.self, from: data)
    }

    func save(_ tracker: LowStorageAlertTracker) {
        guard let data = try? JSONEncoder().encode(tracker) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Keeps the tracker in memory only. Used by tests and UI testing mode.
final class InMemoryLowStorageAlertStore: LowStorageAlertStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tracker: LowStorageAlertTracker?

    init(_ tracker: LowStorageAlertTracker? = nil) { self.tracker = tracker }

    func load() -> LowStorageAlertTracker? { lock.withLock { tracker } }
    func save(_ tracker: LowStorageAlertTracker) { lock.withLock { self.tracker = tracker } }
}

import Foundation

/// When MacCare notifies you that the startup disk is filling up.
enum LowStorageAlert: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    /// "Storage Is Running Low" or worse: under 15 GB or 10% free.
    case runningLow
    /// "Your Startup Disk Is Almost Full" only: under 5 GB or 5% free.
    case almostFull

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Never"
        case .runningLow: "When Storage Is Running Low"
        case .almostFull: "When the Disk Is Almost Full"
        }
    }

    /// The lowest health level that's reported. `nil` when alerts are off.
    var threshold: HealthLevel? {
        switch self {
        case .off: nil
        case .runningLow: .warning
        case .almostFull: .critical
        }
    }
}

/// Decides when a low-storage notification is due, so you hear about it once, not on every check.
///
/// A notification is sent when the disk first reaches the chosen level, again if it gets worse,
/// and once a day while it stays almost full. Once free space recovers above the chosen level,
/// the next drop is reported again. Free space that hovers around a limit never sends more than
/// one notification an hour. It's saved between launches, so opening MacCare again never repeats
/// an alert, and an alert is only recorded when notifications are allowed, so the first one is never
/// lost while permission is still being asked for.
struct LowStorageAlertTracker: Codable, Equatable, Sendable {
    /// How often to remind you while the disk stays almost full.
    static let criticalReminderInterval: TimeInterval = 86_400
    /// The least time between two notifications, whatever happens.
    static let minimumInterval: TimeInterval = 3_600

    /// The worst level reported since free space was last above the chosen level.
    private(set) var reportedLevel: HealthLevel?
    private(set) var lastAlertDate: Date?

    /// Records `level` and returns true when a notification should be sent now. When `canNotify`
    /// is false nothing is recorded, so the alert is sent once notifications are allowed.
    mutating func shouldAlert(level: HealthLevel, setting: LowStorageAlert, canNotify: Bool = true, now: Date) -> Bool {
        guard let threshold = setting.threshold, level >= threshold else {
            reportedLevel = nil
            return false
        }
        guard canNotify else { return false }
        let sinceLast = lastAlertDate.map { now.timeIntervalSince($0) } ?? .infinity
        guard sinceLast >= Self.minimumInterval else { return false }
        let isWorse = reportedLevel.map { level > $0 } ?? true
        let isReminder = level == .critical && sinceLast >= Self.criticalReminderInterval
        guard isWorse || isReminder else { return false }
        reportedLevel = max(reportedLevel ?? level, level)
        lastAlertDate = now
        return true
    }
}

/// How often MacCare scans a folder by itself.
enum AutomaticScanFrequency: String, Codable, CaseIterable, Identifiable, Sendable {
    case never
    case daily
    case weekly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: "Never"
        case .daily: "Every Day"
        case .weekly: "Every Week"
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .never: nil
        case .daily: 86_400
        case .weekly: 7 * 86_400
        }
    }

    /// When the next scan is due, given when the folder was last scanned. `nil` when automatic
    /// scans are off. A folder never scanned is due at once.
    func nextScan(after lastScan: Date?) -> Date? {
        guard let interval else { return nil }
        guard let lastScan else { return .distantPast }
        return lastScan.addingTimeInterval(interval)
    }
}

/// Why an automatic scan that's due hasn't started. Automatic scans never interrupt you: a new
/// scan clears every checkbox and every feature's results, so it waits until nothing is checked,
/// MacCare isn't in front, and no recent duplicate or similar photo search has results.
enum AutomaticScanBlocker: Equatable, Sendable {
    case notDue(Date)
    case off
    case noLocation
    case locationUnavailable
    case scanning
    case appInUse
    case itemsChecked
    case recentResults
    case busy

    var explanation: String {
        switch self {
        case .notDue(let date): "Next scan \(date.formatted(.relative(presentation: .named)))."
        case .off: "Automatic scans are off."
        case .noLocation: "Choose a folder to scan."
        case .locationUnavailable: "MacCare can't open the folder. Locate it again in Scan Locations."
        case .scanning: "Waiting for the current scan to finish."
        case .appInUse: "Due now. Waiting until you switch to another app."
        case .itemsChecked: "Due now. Waiting until no items are checked, because a new scan clears them."
        case .recentResults: "Due now. Waiting a day after your last duplicate or similar photo search, because a new scan clears its results."
        case .busy: "Due now. Waiting for MacCare to finish what it's doing."
        }
    }
}

/// What the app is doing right now, as far as automatic scans are concerned.
struct AutomaticScanConditions: Equatable, Sendable {
    var frequency: AutomaticScanFrequency
    /// The folder to scan, if it's still a scan location.
    var location: ScanLocation?
    var isLocationAvailable: Bool
    /// When that folder was last scanned.
    var lastScan: Date?
    var isScanning: Bool
    var isAppActive: Bool
    var hasCheckedItems: Bool
    /// A cleanup, Put Back, duplicate search or similar photo search is running.
    var isBusy: Bool
    /// When an automatic scan of that folder last started. A scan you stop, or one that fails,
    /// saves no summary, so without this it would start again on every check.
    var lastAttempt: Date? = nil
    /// When the newest duplicate or similar photo search that found something finished.
    var lastSearchResults: Date? = nil

    /// How long an automatic scan waits after a search that found something.
    static let searchResultsHold: TimeInterval = 86_400

    /// Nil when a scan should start now, otherwise why it shouldn't. The next scan is due one
    /// interval after the folder was last scanned, or after the last automatic attempt, if later.
    func blocker(now: Date) -> AutomaticScanBlocker? {
        let last = [lastScan, lastAttempt].compactMap { $0 }.max()
        guard let due = frequency.nextScan(after: last) else { return .off }
        guard location != nil else { return .noLocation }
        guard isLocationAvailable else { return .locationUnavailable }
        if due > now { return .notDue(due) }
        if isScanning { return .scanning }
        if isAppActive { return .appInUse }
        if hasCheckedItems { return .itemsChecked }
        if let lastSearchResults, now.timeIntervalSince(lastSearchResults) < Self.searchResultsHold { return .recentResults }
        if isBusy { return .busy }
        return nil
    }
}

/// A notification MacCare shows. Opening it shows `destination` in the main window.
struct AppNotification: Equatable, Sendable {
    /// Replaces any earlier notification with the same identifier.
    let identifier: String
    let title: String
    let body: String
    let destination: String?

    /// Mentions items MacCare moved that are still in the Trash, since emptying it is the quickest
    /// way to free space. Items MacCare couldn't check aren't mentioned, so this is never a guess.
    static func lowStorage(_ health: StorageHealth, trash: TrashReminder? = nil) -> AppNotification {
        let available = "\(health.usableBytes.formattedBytes) is available on your startup disk."
        if let trash, trash.confirmedBytes > 0 {
            return AppNotification(
                identifier: "lowStorage",
                title: health.title,
                body: "\(available) Emptying the Trash frees \(trash.confirmedBytes.formattedBytes) that MacCare already moved there.",
                destination: "dashboard"
            )
        }
        return AppNotification(
            identifier: "lowStorage",
            title: health.title,
            body: "\(available) Smart Care can show you what's safe to remove.",
            destination: "smartCare"
        )
    }

    /// Reports an automatic scan that finished, with what Smart Care found in it.
    /// Adds the biggest growth since the previous scan, when there was one.
    static func automaticScanFinished(location: String, report: SmartCareReport?, comparison: ScanComparison? = nil) -> AppNotification {
        var body: String
        if let report, report.recommendedBytes > 0 {
            body = "Smart Care found \(report.recommendedBytes.formattedBytes) that's safe to remove"
                + (report.reviewBytes > 0 ? ", and \(report.reviewBytes.formattedBytes) more to review." : ".")
        } else if let report, report.reviewBytes > 0 {
            body = "Smart Care found \(report.reviewBytes.formattedBytes) you may want to review."
        } else {
            body = "Smart Care found nothing to clean up."
        }
        if let growth = comparison?.growthSentence() {
            body = growth + " " + body
        }
        return AppNotification(
            identifier: "automaticScan",
            title: "Scan of \(location) Finished",
            body: body,
            destination: "smartCare"
        )
    }
}

import Foundation

/// Which installed apps to show: all of them, or those not opened in a while.
enum AppUsageFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case notOpenedIn3Months
    case notOpenedIn6Months
    case notOpenedInAYear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All Apps"
        case .notOpenedIn3Months: "Not Opened in 3 Months"
        case .notOpenedIn6Months: "Not Opened in 6 Months"
        case .notOpenedInAYear: "Not Opened in a Year"
        }
    }

    /// How long an app must have gone unopened. `nil` shows every app.
    var days: Int? {
        switch self {
        case .all: nil
        case .notOpenedIn3Months: 90
        case .notOpenedIn6Months: 180
        case .notOpenedInAYear: 365
        }
    }

    /// "in 6 months", for sentences.
    var period: String {
        switch self {
        case .all: ""
        case .notOpenedIn3Months: "in 3 months"
        case .notOpenedIn6Months: "in 6 months"
        case .notOpenedInAYear: "in a year"
        }
    }
}

extension InstalledApp {
    /// The app hasn't been opened for at least `days` days, as far as macOS recorded. An app never
    /// opened counts from when it was added, so a new app isn't called unused. Apps that come with
    /// macOS are never unused here, since MacCare doesn't remove them.
    func isUnused(forDays days: Int, now: Date) -> Bool {
        guard !isAppleApp else { return false }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        if let lastUsedDate { return lastUsedDate < cutoff }
        if let addedDate { return addedDate < cutoff }
        return true
    }

    /// When the app was last opened, in words.
    func usageDescription(now: Date) -> String {
        if let lastUsedDate {
            return "Last opened \(lastUsedDate.formatted(.relative(presentation: .named, unitsStyle: .wide)))"
        }
        if let addedDate {
            return "Not opened since it was added \(addedDate.formatted(.relative(presentation: .named, unitsStyle: .wide)))"
        }
        return "No record of being opened"
    }
}

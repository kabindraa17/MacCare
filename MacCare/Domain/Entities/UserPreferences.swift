import Foundation

/// The app's color scheme.
enum AppearancePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// How long cleanup history is kept. Only the record is removed when it expires, never the item.
enum HistoryRetention: Int, Codable, CaseIterable, Identifiable, Sendable {
    case thirtyDays = 30
    case ninetyDays = 90
    case sixMonths = 180
    case oneYear = 365
    case forever = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .thirtyDays: "30 Days"
        case .ninetyDays: "90 Days"
        case .sixMonths: "6 Months"
        case .oneYear: "1 Year"
        case .forever: "Forever"
        }
    }

    /// Records older than this date are removed. `nil` keeps every record.
    func cutoff(now: Date) -> Date? {
        self == .forever ? nil : now.addingTimeInterval(-Double(rawValue) * 86_400)
    }
}

/// Settings the user chooses in MacCare's Settings. Stored as JSON, and decoded leniently so a
/// setting added later never makes an older file unreadable.
struct UserPreferences: Codable, Equatable, Sendable {
    var appearance: AppearancePreference = .system
    /// Include dot-files and hidden items in scans.
    var includeHiddenFiles = true
    /// Files at least this large count as large: on the dashboard, and as the starting filter in
    /// Large & Old Files.
    var largeFileSize: Int64 = 100_000_000
    /// The starting age filter in Large & Old Files. `nil` means any age.
    var oldFileDays: Int?
    /// Folders that scans skip entirely. Absolute paths.
    var excludedFolders: [String] = []
    /// Folders MacCare never moves to the Trash, together with everything inside them. Absolute paths.
    var protectedFolders: [String] = []
    var historyRetention: HistoryRetention = .forever
    /// Show free space and quick actions in the menu bar.
    var showInMenuBar = true
    var lowStorageAlert: LowStorageAlert = .off
    var automaticScanFrequency: AutomaticScanFrequency = .never
    /// The scan location automatic scans use. `nil` until you choose one.
    var automaticScanLocationID: UUID?
    /// Report what Smart Care found after each automatic scan.
    var notifyAfterAutomaticScan = true
    /// The welcome guide was finished or skipped, so it doesn't open at launch again.
    var hasSeenWelcome = false

    /// Settings that send notifications are on.
    var needsNotifications: Bool {
        lowStorageAlert != .off || (automaticScanFrequency != .never && notifyAfterAutomaticScan)
    }

    static let largeFileSizeChoices: [Int64] = [10_000_000, 50_000_000, 100_000_000, 250_000_000, 500_000_000, 1_000_000_000]
    static let oldFileDayChoices: [Int?] = [nil, 30, 90, 180, 365, 730]

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = UserPreferences()
        appearance = (try? container.decodeIfPresent(AppearancePreference.self, forKey: .appearance)) ?? defaults.appearance
        includeHiddenFiles = (try? container.decodeIfPresent(Bool.self, forKey: .includeHiddenFiles)) ?? defaults.includeHiddenFiles
        largeFileSize = (try? container.decodeIfPresent(Int64.self, forKey: .largeFileSize)) ?? defaults.largeFileSize
        oldFileDays = (try? container.decodeIfPresent(Int.self, forKey: .oldFileDays)) ?? defaults.oldFileDays
        excludedFolders = (try? container.decodeIfPresent([String].self, forKey: .excludedFolders)) ?? defaults.excludedFolders
        protectedFolders = (try? container.decodeIfPresent([String].self, forKey: .protectedFolders)) ?? defaults.protectedFolders
        historyRetention = (try? container.decodeIfPresent(HistoryRetention.self, forKey: .historyRetention)) ?? defaults.historyRetention
        showInMenuBar = (try? container.decodeIfPresent(Bool.self, forKey: .showInMenuBar)) ?? defaults.showInMenuBar
        lowStorageAlert = (try? container.decodeIfPresent(LowStorageAlert.self, forKey: .lowStorageAlert)) ?? defaults.lowStorageAlert
        automaticScanFrequency = (try? container.decodeIfPresent(AutomaticScanFrequency.self, forKey: .automaticScanFrequency)) ?? defaults.automaticScanFrequency
        automaticScanLocationID = (try? container.decodeIfPresent(UUID.self, forKey: .automaticScanLocationID)) ?? defaults.automaticScanLocationID
        notifyAfterAutomaticScan = (try? container.decodeIfPresent(Bool.self, forKey: .notifyAfterAutomaticScan)) ?? defaults.notifyAfterAutomaticScan
        hasSeenWelcome = (try? container.decodeIfPresent(Bool.self, forKey: .hasSeenWelcome)) ?? defaults.hasSeenWelcome
    }

    /// Options for the next scan.
    var scanOptions: ScanOptions {
        var options = ScanOptions()
        options.includeHiddenFiles = includeHiddenFiles
        options.excludedPaths = excludedFolders
        options.largeFileThreshold = largeFileSize
        return options
    }

    /// The filters Large & Old Files starts with, and returns to when they're reset.
    var largeOldFilesDefaults: LargeOldFilesCriteria {
        var criteria = LargeOldFilesCriteria()
        criteria.minimumSize = largeFileSize
        criteria.notModifiedForDays = oldFileDays
        return criteria
    }
}

/// Adds or removes a folder in a list of paths, keeping the list free of duplicates and of
/// folders already covered by another entry.
enum FolderList {
    /// Adds `path` unless it's already listed or inside a listed folder. Listed folders inside the
    /// new one are replaced by it. Returns false if nothing changed.
    @discardableResult
    static func add(_ path: String, to list: inout [String]) -> Bool {
        let normalized = PathNormalizer.normalizedPath(URL(filePath: path))
        if list.contains(where: { $0 == normalized || PathNormalizer.isDescendant(normalized, of: $0) }) {
            return false
        }
        list.removeAll { PathNormalizer.isDescendant($0, of: normalized) }
        list.append(normalized)
        list.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return true
    }
}

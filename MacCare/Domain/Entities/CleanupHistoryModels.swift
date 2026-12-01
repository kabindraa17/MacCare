import Foundation

/// Where a trashed item is now, as far as MacCare can tell.
enum TrashState: Sendable, Equatable {
    /// The item is still in the Trash.
    case inTrash
    /// Something is at the item's original location again, usually because it was put back.
    case backInPlace
    /// It's not in the Trash and not back where it was: the Trash was emptied, or the item was
    /// moved or deleted from the Trash.
    case gone
    /// MacCare couldn't look. macOS protects the Trash, so this usually means Full Disk Access is off.
    case unknown
    /// The item was never moved, because it was skipped or failed.
    case notTrashed

    var title: String {
        switch self {
        case .inTrash: "In Trash"
        case .backInPlace: "Back in place"
        case .gone: "No longer in Trash"
        case .unknown: "Can't check"
        case .notTrashed: "—"
        }
    }

    var explanation: String {
        switch self {
        case .inTrash: "The item is in the Trash. You can restore it until the Trash is emptied."
        case .backInPlace: "There's an item at the original location again, usually because it was put back."
        case .gone: "The item isn't in the Trash anymore. The Trash may have been emptied."
        case .unknown: "macOS protects the Trash. Turn on Full Disk Access for MacCare to check it, or look in Finder."
        case .notTrashed: "This item wasn't moved."
        }
    }
}

/// Filters for the cleanup history list.
struct CleanupHistoryFilter: Equatable, Sendable {
    enum StatusFilter: String, CaseIterable, Identifiable, Sendable {
        case all, moved, inTrash, notMoved

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "All Results"
            case .moved: "Moved to Trash"
            case .inTrash: "Still in Trash"
            case .notMoved: "Skipped or Failed"
            }
        }
    }

    enum Period: Int, CaseIterable, Identifiable, Sendable {
        case day = 1, week = 7, month = 30, all = 0

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .day: "Last 24 Hours"
            case .week: "Last 7 Days"
            case .month: "Last 30 Days"
            case .all: "Any Time"
            }
        }
    }

    var status: StatusFilter = .all
    var source: CleanupSource?
    var period: Period = .all
    var searchText = ""

    var isActive: Bool { status != .all || source != nil || period != .all || !searchText.isEmpty }

    func matches(_ record: CleanupRecord, state: TrashState?, now: Date) -> Bool {
        switch status {
        case .all: break
        case .moved: guard record.status == .trashed else { return false }
        case .inTrash: guard state == .inTrash else { return false }
        case .notMoved: guard record.status != .trashed else { return false }
        }
        if let source, record.source != source { return false }
        if period != .all, record.date < now.addingTimeInterval(-Double(period.rawValue) * 86_400) { return false }
        let search = searchText.trimmingCharacters(in: .whitespaces)
        if !search.isEmpty, !record.name.localizedStandardContains(search), !record.originalPath.localizedStandardContains(search) {
            return false
        }
        return true
    }
}

/// Totals for a set of cleanup records.
struct CleanupHistorySummary: Equatable, Sendable {
    var movedCount = 0
    var movedBytes: Int64 = 0
    var inTrashCount = 0
    var inTrashBytes: Int64 = 0
    var notMovedCount = 0
    var restoredCount = 0
    /// Trashed items whose whereabouts couldn't be checked, usually because the Trash is protected.
    var uncheckedCount = 0

    init() {}

    init(records: [CleanupRecord], states: [UUID: TrashState]) {
        for record in records {
            if record.status == .trashed {
                movedCount += 1
                movedBytes += record.allocatedSize
                if states[record.id] == .inTrash {
                    inTrashCount += 1
                    inTrashBytes += record.allocatedSize
                }
                if record.restoredDate != nil { restoredCount += 1 }
                if (states[record.id] ?? .unknown) == .unknown { uncheckedCount += 1 }
            } else {
                notMovedCount += 1
            }
        }
    }
}

/// The outcome of putting one item back.
struct RestoreResult: Sendable, Identifiable {
    enum Outcome: Sendable, Equatable {
        case restored
        case failed(String)
    }

    let record: CleanupRecord
    let outcome: Outcome

    var id: UUID { record.id }
    var isRestored: Bool { outcome == .restored }
}

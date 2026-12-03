import Foundation
import Observation
import os

/// Keeps track of how much from MacCare's cleanups is still in the Trash, so the Dashboard, the
/// menu bar and notifications can remind you that the space is freed only when you empty it.
///
/// Checking the Trash means looking up every item on disk, and the history can hold thousands, so
/// items whose answer can't change aren't checked again: items that are gone or were put back, and
/// items older than a week that MacCare couldn't check (they only count if seen in the Trash, and
/// macOS hides the Trash from MacCare). Those are checked again the next time MacCare opens.
@Observable
@MainActor
final class TrashReminderModel {
    /// How often activating MacCare, or opening the Dashboard or menu bar, checks again.
    static let minimumInterval: TimeInterval = 30

    /// `nil` when nothing from MacCare's cleanups is waiting in the Trash.
    private(set) var reminder: TrashReminder?

    private let history: any CleanupHistoryRepository
    private let restorer: any TrashRestoring
    private let actions: any FileActionsPerforming
    /// Only the newest refresh may publish, so a slow check never overwrites a newer one.
    @ObservationIgnored private var generation = 0
    /// The latest known state of each trashed item.
    @ObservationIgnored private var knownStates: [UUID: TrashState] = [:]
    @ObservationIgnored private var lastRefresh: Date?

    init(history: any CleanupHistoryRepository, restorer: any TrashRestoring, actions: any FileActionsPerforming) {
        self.history = history
        self.restorer = restorer
        self.actions = actions
    }

    /// Reads the cleanup history and checks where each trashed item that can still count is now.
    func refresh(now: Date = Date()) async {
        generation += 1
        let current = generation
        lastRefresh = now
        let records: [CleanupRecord]
        do {
            records = try await history.loadAll().filter { $0.status == .trashed && $0.restoredDate == nil }
        } catch {
            Logger.persistence.error("Loading cleanup history for the Trash reminder failed: \(error.localizedDescription, privacy: .public)")
            // Never show figures MacCare can no longer back up.
            if current == generation { reminder = nil }
            return
        }

        let cutoff = now.addingTimeInterval(-TrashReminder.uncheckedWindow)
        let toCheck = records.filter { record in
            switch knownStates[record.id] {
            case .gone, .backInPlace, .notTrashed: false
            case .unknown: record.date >= cutoff
            case .inTrash, nil: true
            }
        }
        let fresh = toCheck.isEmpty ? [:] : await restorer.states(for: toCheck)
        guard current == generation else { return }
        knownStates.merge(fresh) { _, new in new }
        reminder = TrashReminder(records: records, states: knownStates, now: now)
    }

    /// Refreshes unless that happened in the last half minute. For checks that happen often, such
    /// as when MacCare comes to the front.
    func refreshIfStale(now: Date = Date()) async {
        if let lastRefresh, now.timeIntervalSince(lastRefresh) < Self.minimumInterval { return }
        await refresh(now: now)
    }

    /// Shows the waiting items in Finder, where you can empty the Trash or put items back.
    func showInFinder() {
        guard let reminder, !reminder.trashURLs.isEmpty else { return }
        actions.revealInFinder(Array(reminder.trashURLs.prefix(100)))
    }
}

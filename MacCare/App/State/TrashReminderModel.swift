import Foundation
import Observation
import os

/// Keeps track of how much from MacCare's cleanups is still in the Trash, so the Dashboard, the
/// menu bar and notifications can remind you that the space is freed only when you empty it.
@Observable
@MainActor
final class TrashReminderModel {
    /// `nil` when nothing from MacCare's cleanups is waiting in the Trash.
    private(set) var reminder: TrashReminder?

    private let history: any CleanupHistoryRepository
    private let restorer: any TrashRestoring
    private let actions: any FileActionsPerforming
    /// Only the newest refresh may publish, so a slow check never overwrites a newer one.
    @ObservationIgnored private var generation = 0

    init(history: any CleanupHistoryRepository, restorer: any TrashRestoring, actions: any FileActionsPerforming) {
        self.history = history
        self.restorer = restorer
        self.actions = actions
    }

    /// Reads the cleanup history and checks where each trashed item is now.
    func refresh(now: Date = Date()) async {
        generation += 1
        let current = generation
        let records: [CleanupRecord]
        do {
            records = try await history.loadAll().filter { $0.status == .trashed && $0.restoredDate == nil }
        } catch {
            Logger.persistence.error("Loading cleanup history for the Trash reminder failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        let states = await restorer.states(for: records)
        guard current == generation else { return }
        reminder = TrashReminder(records: records, states: states, now: now)
    }

    /// Shows the waiting items in Finder, where you can empty the Trash or put items back.
    func showInFinder() {
        guard let reminder, !reminder.trashURLs.isEmpty else { return }
        actions.revealInFinder(Array(reminder.trashURLs.prefix(100)))
    }
}

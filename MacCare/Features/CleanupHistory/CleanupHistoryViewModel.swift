import Foundation
import Observation
import os

/// Every item MacCare tried to move to the Trash, where each one is now, and putting items back.
@Observable
@MainActor
final class CleanupHistoryViewModel {
    private(set) var records: [CleanupRecord] = []
    /// Where each trashed item is now. Missing until the Trash has been checked.
    private(set) var states: [UUID: TrashState] = [:]
    /// Records that match the filter, in the current sort order.
    private(set) var visibleRecords: [CleanupRecord] = []
    private(set) var summary = CleanupHistorySummary()
    private(set) var isLoaded = false
    private(set) var isCheckingTrash = false
    private(set) var loadError: String?
    private(set) var isRestoring = false
    /// The outcome of the last Restore, shown until dismissed.
    var restoreResults: [RestoreResult]?

    var filter = CleanupHistoryFilter() {
        didSet { if filter != oldValue { recompute() } }
    }
    var sortOrder: [KeyPathComparator<CleanupRecord>] = [KeyPathComparator(\CleanupRecord.date, order: .reverse)] {
        didSet { if sortOrder != oldValue { recompute() } }
    }
    var tableSelection: Set<CleanupRecord.ID> = []

    /// Called after records are removed or items are restored, so other views can update.
    @ObservationIgnored var onHistoryChanged: (() -> Void)?
    /// Called with the original paths of items that were put back.
    @ObservationIgnored var onItemsRestored: (([String]) -> Void)?
    /// Opens access to every granted folder and returns their URLs. Items are only put back inside them.
    @ObservationIgnored var grantedRoots: () async -> [URL] = { [] }
    /// Folders the user protected in Settings. Items are never put back inside them.
    @ObservationIgnored var protectedFolders: () -> [String] = { [] }
    /// Reports when putting items back ends, for VoiceOver.
    @ObservationIgnored var announce: (String) -> Void = { _ in }

    private let history: any CleanupHistoryRepository
    private let restorer: any TrashRestoring
    private let actions: any FileActionsPerforming
    private let errors: ErrorCenter
    @ObservationIgnored private var recordsByID: [UUID: CleanupRecord] = [:]
    @ObservationIgnored private var trashCheck: Task<Void, Never>?

    init(history: any CleanupHistoryRepository, restorer: any TrashRestoring, actions: any FileActionsPerforming, errors: ErrorCenter) {
        self.history = history
        self.restorer = restorer
        self.actions = actions
        self.errors = errors
    }

    // MARK: - Loading

    /// Reloads the records and checks the Trash again.
    func load() async {
        do {
            setRecords(try await history.loadAll())
            loadError = nil
        } catch {
            Logger.persistence.error("Loading cleanup history failed: \(error.localizedDescription, privacy: .public)")
            loadError = error.localizedDescription
        }
        isLoaded = true
        await checkTrash()
    }

    /// Looks up where each trashed item is now. Runs in the background.
    func checkTrash() async {
        trashCheck?.cancel()
        let trashed = records.filter { $0.status == .trashed }
        let restorer = restorer
        isCheckingTrash = true
        let task = Task { [weak self] in
            let states = await restorer.states(for: trashed)
            guard !Task.isCancelled, let self else { return }
            self.states = states
            self.isCheckingTrash = false
            self.recompute()
        }
        trashCheck = task
        await task.value
    }

    private func setRecords(_ newRecords: [CleanupRecord]) {
        records = newRecords
        recordsByID = Dictionary(newRecords.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        tableSelection.formIntersection(recordsByID.keys)
        recompute()
    }

    private func recompute(now: Date = Date()) {
        let filter = filter
        let states = states
        let matching = records.filter { filter.matches($0, state: states[$0.id], now: now) }
        visibleRecords = matching.sorted(using: sortOrder)
        summary = CleanupHistorySummary(records: records, states: states)
    }

    func record(id: UUID) -> CleanupRecord? {
        recordsByID[id]
    }

    func state(of record: CleanupRecord) -> TrashState {
        if record.status != .trashed { return .notTrashed }
        return states[record.id] ?? .unknown
    }

    /// Sources that appear in the history, for the filter menu.
    var sources: [CleanupSource] {
        var seen = Set<CleanupSource>()
        return records.compactMap { seen.insert($0.source).inserted ? $0.source : nil }
            .sorted { $0.displayName < $1.displayName }
    }

    // MARK: - Actions

    /// Items that can be put back: moved by MacCare, not already restored, and not known to be gone.
    func canRestore(_ record: CleanupRecord) -> Bool {
        guard record.status == .trashed, record.trashPath != nil, record.restoredDate == nil else { return false }
        switch state(of: record) {
        case .inTrash, .unknown: return true
        case .backInPlace, .gone, .notTrashed: return false
        }
    }

    func restorable(_ ids: Set<UUID>) -> [CleanupRecord] {
        ids.compactMap { recordsByID[$0] }.filter(canRestore)
    }

    /// Puts items back where they came from. Nothing is ever replaced.
    func restore(_ ids: Set<UUID>) async {
        let targets = restorable(ids)
        guard !targets.isEmpty, !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }

        let roots = await grantedRoots()
        let results = await restorer.restore(targets, allowedRoots: roots, userProtected: protectedFolders())
        let restored = results.filter(\.isRestored).map(\.record)
        if !restored.isEmpty {
            do {
                try await history.markRestored(Set(restored.map(\.id)), on: Date())
            } catch {
                errors.present("Items Restored, but History Wasn't Updated", error)
            }
            onItemsRestored?(restored.map(\.originalPath))
            onHistoryChanged?()
        }
        restoreResults = results
        let failed = results.count - restored.count
        announce("Put back \(restored.count.formatted()) of \(results.count.formatted()) \(results.count == 1 ? "item" : "items")." + (failed > 0 ? " \(failed.formatted()) couldn't be put back." : ""))
        await load()
    }

    /// Shows trashed items in Finder, where they can also be put back.
    func showInTrash(_ ids: Set<UUID>) {
        let urls = ids.compactMap { recordsByID[$0] }
            .filter { state(of: $0) == .inTrash || state(of: $0) == .unknown }
            .compactMap(\.trashURL)
        actions.revealInFinder(Array(urls.prefix(100)))
    }

    func revealOriginal(_ record: CleanupRecord) {
        if state(of: record) == .backInPlace || record.status != .trashed {
            actions.revealInFinder([record.url])
        } else if !actions.openContainingFolder(record.url) {
            errors.present(
                title: "Couldn't Open the Original Folder",
                message: "The folder that contained “\(record.name)” may no longer exist."
            )
        }
    }

    func copyPaths(_ ids: Set<UUID>) {
        actions.copyPaths(ids.compactMap { recordsByID[$0]?.url })
    }

    // MARK: - Removing records

    /// Forgets every record. Items stay wherever they are.
    func clearHistory() async {
        do {
            try await history.removeAll()
        } catch {
            errors.present("Couldn't Clear the History", error)
        }
        await load()
        onHistoryChanged?()
    }

    /// Removes records older than the retention period chosen in Settings.
    func applyRetention(_ retention: HistoryRetention, now: Date = Date()) async {
        guard let cutoff = retention.cutoff(now: now) else { return }
        do {
            let removed = try await history.removeRecords(before: cutoff)
            guard removed > 0 else { return }
            if isLoaded { await load() }
            onHistoryChanged?()
        } catch {
            Logger.persistence.error("Applying history retention failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension CleanupRecord {
    /// For sorting by the feature that moved the item.
    var sourceName: String { source.displayName }
    /// For sorting by result: moved first, then skipped, then failed.
    var statusRank: Int {
        switch status {
        case .trashed: 0
        case .skipped: 1
        case .failed: 2
        }
    }
}

import Foundation
import Observation

/// Everything in the Trash, putting back items MacCare moved, and deleting items for good.
///
/// Put Back uses Cleanup History, so it gets the same checks: only items MacCare moved (the only
/// ones whose original location is known), only into folders you granted, and never replacing
/// anything. Deleting is the one permanent action in MacCare, and always asks first.
@Observable
@MainActor
final class TrashViewModel {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var state: State = .idle
    /// macOS didn't let MacCare list the Trash, so only the items MacCare moved there are shown.
    /// It protects the Trash: listing it needs Full Disk Access.
    private(set) var showsOnlyMacCareItems = false
    private(set) var items: [TrashItem] = []
    /// Sizes measured after listing, by path.
    private(set) var sizes: [String: Int64] = [:]
    var tableSelection: Set<TrashItem.ID> = []
    var sortOrder: [KeyPathComparator<TrashItem>] = [KeyPathComparator(\TrashItem.trashedDate, order: .reverse)]
    /// Items waiting for you to confirm deleting them.
    var pendingDeletion: [TrashItem]?
    /// The outcome of the last Delete, shown when something couldn't be deleted.
    var deletionResults: [PermanentDeletionResult]?
    /// The outcome of the last Put Back.
    var putBackResults: [RestoreResult]?
    private(set) var isWorking = false

    /// Called after items are deleted for good, so other views can update.
    @ObservationIgnored var onItemsDeleted: (([String]) -> Void)?
    /// Reports when deleting or putting back ends, for VoiceOver.
    @ObservationIgnored var announce: (String) -> Void = { _ in }

    private let service: any TrashManaging
    private let history: CleanupHistoryViewModel
    private let actions: any FileActionsPerforming
    @ObservationIgnored private var sizingTask: Task<Void, Never>?

    init(service: any TrashManaging, history: CleanupHistoryViewModel, actions: any FileActionsPerforming) {
        self.service = service
        self.history = history
        self.actions = actions
    }

    // MARK: - Loading

    func load() async {
        if state != .loaded { state = .loading }
        if !history.isLoaded { await history.load() }
        let found: [TrashItem]
        switch await service.contents() {
        case .items(let listed):
            found = listed
            showsOnlyMacCareItems = false
        case .noAccess:
            // macOS still lets MacCare read items whose path it knows, which Cleanup History records.
            let paths = history.records.filter { $0.status == .trashed && $0.restoredDate == nil }.compactMap(\.trashPath)
            found = await service.items(atPaths: paths)
            showsOnlyMacCareItems = true
        case .failed(let message):
            items = []
            state = .failed(message)
            return
        }
        items = found
        sizes = sizes.filter { path, _ in found.contains { $0.path == path } }
        tableSelection = tableSelection.filter { id in found.contains { $0.id == id } }
        state = .loaded
        measure()
    }

    /// Checks the Trash again if the Trash screen has been opened, after something was moved there.
    func reloadIfLoaded() async {
        guard state != .idle else { return }
        await load()
    }

    private func measure() {
        sizingTask?.cancel()
        let pending = items.filter { $0.allocatedSize == nil && sizes[$0.path] == nil }
        let service = service
        sizingTask = Task { [weak self] in
            for item in pending {
                guard !Task.isCancelled else { return }
                if let size = await service.size(of: item) { self?.sizes[item.path] = size }
            }
        }
    }

    /// Waits for folder sizes. Used by tests.
    func waitForSizes() async {
        await sizingTask?.value
    }

    func size(of item: TrashItem) -> Int64? {
        item.allocatedSize ?? sizes[item.path]
    }

    /// Items in the chosen order.
    var sortedItems: [TrashItem] {
        items.sorted(using: sortOrder)
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + (size(of: $1) ?? 0) } }
    /// Some folders are still being measured.
    var isMeasuring: Bool { items.contains { size(of: $0) == nil } }

    var selectedItems: [TrashItem] {
        items.filter { tableSelection.contains($0.id) }
    }

    // MARK: - Where items came from

    /// The Cleanup History record for an item MacCare moved to the Trash.
    func record(for item: TrashItem) -> CleanupRecord? {
        history.records.first { $0.status == .trashed && $0.restoredDate == nil && $0.trashPath == item.path }
    }

    /// Where the item was before, if MacCare moved it. Other items' locations are known only to Finder.
    func originalFolder(of item: TrashItem) -> String? {
        record(for: item)?.folderPath
    }

    func canPutBack(_ item: TrashItem) -> Bool {
        record(for: item).map(history.canRestore) ?? false
    }

    // MARK: - Actions

    /// Puts back the selected items MacCare moved. Others are skipped; Finder can put them back.
    func putBack(_ targets: [TrashItem]) async {
        let ids = Set(targets.compactMap { record(for: $0) }.filter(history.canRestore).map(\.id))
        guard !ids.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        await history.restore(ids)
        putBackResults = history.restoreResults
        history.restoreResults = nil
        tableSelection = []
        await load()
    }

    /// Asks to delete items for good.
    func requestDeletion(of targets: [TrashItem]) {
        guard !targets.isEmpty else { return }
        pendingDeletion = targets
    }

    /// Deletes the items you confirmed, for good. The confirmation passes the items it showed:
    /// SwiftUI dismisses it, which clears `pendingDeletion`, before this runs.
    func confirmDeletion(_ targets: [TrashItem]) async {
        pendingDeletion = nil
        guard !targets.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let results = await service.delete(targets)
        let deleted = results.filter(\.isDeleted).map(\.item.path)
        if results.contains(where: { !$0.isDeleted }) { deletionResults = results }
        announce("Deleted \(deleted.count.formatted()) of \(results.count.formatted()) \(results.count == 1 ? "item" : "items").")
        tableSelection = []
        if !deleted.isEmpty { onItemsDeleted?(deleted) }
        await load()
        await history.checkTrash()
    }

    func showInFinder(_ targets: [TrashItem]) {
        actions.revealInFinder(Array(targets.prefix(100).map(\.url)))
    }

    /// A sentence naming the items to delete and how much they take, for the confirmation.
    func deletionSummary(_ targets: [TrashItem]) -> String {
        let names = targets.prefix(2).map { "“\($0.name)”" }
        let rest = targets.count - names.count
        let named = rest > 0 ? names.joined(separator: ", ") + " and \(rest.formatted()) more" : ListFormatter.localizedString(byJoining: names)
        let bytes = targets.reduce(Int64(0)) { $0 + (size(of: $1) ?? 0) }
        let total = bytes > 0 ? " (\(bytes.formattedBytes))" : ""
        return "\(named)\(total) will be deleted immediately. You can't undo this."
    }
}

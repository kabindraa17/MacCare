import Foundation
import Observation

/// Checked items, keyed by absolute path. Because selection doesn't depend on row order or on
/// which folder is showing, it survives sorting, filtering and navigation.
///
/// Totals are worked out when they're read, not on every change. Checking a group checks its items
/// one by one, so recomputing after each would take quadratic time for large groups.
@Observable
@MainActor
final class FileSelectionModel {
    private(set) var items: [String: SelectedItem] = [:] {
        didSet { totals = nil }
    }
    @ObservationIgnored private var totals: (bytes: Int64, hasUnmeasured: Bool)?

    /// Combined size of the checked items, counting items inside checked folders only once.
    var totalBytes: Int64 { currentTotals.bytes }
    /// True when a checked folder's size hasn't been measured, so `totalBytes` may be low.
    var hasUnmeasuredItems: Bool { currentTotals.hasUnmeasured }

    private var currentTotals: (bytes: Int64, hasUnmeasured: Bool) {
        // Reading `items` registers the dependency, so views update when the selection changes.
        let current = items
        if let totals { return totals }
        let topLevel = SelectionMath.topLevel(Array(current.values)).kept
        let computed = (topLevel.reduce(Int64(0)) { $0 + $1.allocatedSize }, topLevel.contains { !$0.isSizeKnown })
        totals = computed
        return computed
    }

    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }
    var allItems: [SelectedItem] { Array(items.values) }

    func isSelected(_ path: String) -> Bool {
        items[path] != nil
    }

    func setSelected(_ item: SelectedItem, _ selected: Bool) {
        if selected {
            items[item.path] = item
        } else {
            items.removeValue(forKey: item.path)
        }
    }

    func toggle(_ item: SelectedItem) {
        setSelected(item, !isSelected(item.path))
    }

    func select(_ newItems: some Sequence<SelectedItem>) {
        for item in newItems {
            items[item.path] = item
        }
    }

    func deselect(paths: some Sequence<String>) {
        // Only mutate for checked paths, so unrelated removals don't redraw views.
        for path in paths where items[path] != nil {
            items.removeValue(forKey: path)
        }
    }

    /// Updates stored sizes for items that are already checked (for example, after a folder is measured).
    func refresh(_ updated: some Sequence<SelectedItem>) {
        for item in updated where items[item.path] != nil && items[item.path] != item {
            items[item.path] = item
        }
    }

    func clear() {
        guard !items.isEmpty else { return }
        items.removeAll()
    }
}

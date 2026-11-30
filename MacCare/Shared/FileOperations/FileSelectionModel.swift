import Foundation
import Observation

/// Checked items, keyed by absolute path. Because selection doesn't depend on row order or on
/// which folder is showing, it survives sorting, filtering and navigation.
@Observable
@MainActor
final class FileSelectionModel {
    private(set) var items: [String: SelectedItem] = [:]
    /// Combined size of the checked items, counting items inside checked folders only once.
    private(set) var totalBytes: Int64 = 0
    /// True when a checked folder's size hasn't been measured, so `totalBytes` may be low.
    private(set) var hasUnmeasuredItems = false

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
        recompute()
    }

    func toggle(_ item: SelectedItem) {
        setSelected(item, !isSelected(item.path))
    }

    func select(_ newItems: some Sequence<SelectedItem>) {
        for item in newItems {
            items[item.path] = item
        }
        recompute()
    }

    func deselect(paths: some Sequence<String>) {
        var changed = false
        for path in paths where items.removeValue(forKey: path) != nil {
            changed = true
        }
        if changed { recompute() }
    }

    /// Updates stored sizes for items that are already checked (for example, after a folder is measured).
    func refresh(_ updated: some Sequence<SelectedItem>) {
        var changed = false
        for item in updated where items[item.path] != nil && items[item.path] != item {
            items[item.path] = item
            changed = true
        }
        if changed { recompute() }
    }

    func clear() {
        guard !items.isEmpty else { return }
        items.removeAll()
        recompute()
    }

    private func recompute() {
        let topLevel = SelectionMath.topLevel(Array(items.values)).kept
        totalBytes = topLevel.reduce(0) { $0 + $1.allocatedSize }
        hasUnmeasuredItems = topLevel.contains { !$0.isSizeKnown }
    }
}

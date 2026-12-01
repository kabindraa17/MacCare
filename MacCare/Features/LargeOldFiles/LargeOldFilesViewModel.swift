import Foundation
import Observation

/// Finds large and old files in the latest scan result. Filtering runs in the background against
/// an index built once per result, so changing a filter doesn't rescan the disk. When items move to
/// the Trash the scan result is updated, and the list is rebuilt from it.
@Observable
@MainActor
final class LargeOldFilesViewModel {
    typealias Row = LargeOldFilesReport.Row

    /// Identifies the work needed for the view's current inputs. The view restarts `refresh`
    /// whenever this changes.
    struct RefreshKey: Hashable {
        let resultID: UUID
        let root: ObjectIdentifier
        let criteria: LargeOldFilesCriteria
    }

    var criteria = LargeOldFilesCriteria()
    /// The filters chosen in Settings. Reset returns to these.
    private(set) var defaultCriteria = LargeOldFilesCriteria()
    var sortOrder: [KeyPathComparator<Row>] = [KeyPathComparator(\Row.allocatedSize, order: .reverse)]
    var tableSelection: Set<Row.ID> = []

    private(set) var report: LargeOldFilesReport?
    private(set) var isWorking = false
    private(set) var failureMessage: String?

    @ObservationIgnored private var index: ScanFileIndex?
    /// Increases whenever `report` is replaced, so the sort cache knows when it's stale.
    @ObservationIgnored private var reportGeneration = 0
    @ObservationIgnored private var sortCache: (generation: Int, order: [KeyPathComparator<Row>], sorted: [Row])?

    func refreshKey(for result: ScanResult) -> RefreshKey {
        RefreshKey(resultID: result.id, root: ObjectIdentifier(result.root), criteria: criteria)
    }

    /// Brings the report up to date for `result` and the current criteria. Cancelling the calling
    /// task stops the work and keeps the previous report.
    func refresh(for result: ScanResult, now: Date = Date(), debounce: Duration = .milliseconds(150)) async {
        let criteria = criteria
        isWorking = true
        failureMessage = nil
        do {
            let index: ScanFileIndex
            if let cached = self.index, cached.isCurrent(for: result) {
                index = cached
                // Typing in the search field changes the criteria on every keystroke.
                if debounce > .zero, report != nil { try await Task.sleep(for: debounce) }
            } else {
                // Never offer rows from a different scan, even briefly.
                if report != nil, self.index?.resultID != result.id {
                    report = nil
                    tableSelection = []
                }
                index = try await ScanFileIndex.build(from: result)
                self.index = index
            }
            let report = try await LargeOldFilesReport.build(index: index, criteria: criteria, now: now)
            guard !Task.isCancelled else { return }
            self.report = report
            reportGeneration += 1
            let visible = Set(report.rows.map(\.id))
            tableSelection.formIntersection(visible)
            isWorking = false
        } catch is CancellationError {
            // A newer refresh has started, or the view went away. It owns `isWorking` now.
        } catch {
            failureMessage = error.localizedDescription
            isWorking = false
        }
    }

    /// The report, if it was built from `result`. A report from an earlier scan is never shown.
    func report(for result: ScanResult) -> LargeOldFilesReport? {
        report?.resultID == result.id ? report : nil
    }

    /// Rows in the current sort order. Cached so large lists aren't re-sorted on every redraw.
    var sortedRows: [Row] {
        guard let rows = report?.rows else { return [] }
        if let cache = sortCache, cache.generation == reportGeneration, cache.order == sortOrder {
            return cache.sorted
        }
        let sorted = rows.sorted(using: sortOrder)
        sortCache = (reportGeneration, sortOrder, sorted)
        return sorted
    }

    func resetFilters() {
        criteria = defaultCriteria
    }

    /// Uses new default filters from Settings. Filters the user hasn't changed follow along.
    func applyDefaults(_ defaults: LargeOldFilesCriteria) {
        if criteria == defaultCriteria { criteria = defaults }
        defaultCriteria = defaults
    }

    static func sizeTitle(_ bytes: Int64) -> String {
        bytes == 0 ? "Any Size" : "\(bytes.formattedBytes) or Larger"
    }

    static func ageTitle(_ days: Int?) -> String {
        guard let days else { return "Any Time" }
        switch days {
        case 30: return "Over 1 Month Ago"
        case 90: return "Over 3 Months Ago"
        case 180: return "Over 6 Months Ago"
        case 365: return "Over 1 Year Ago"
        case 730: return "Over 2 Years Ago"
        case 1_825: return "Over 5 Years Ago"
        default: return "Over \(days) Days Ago"
        }
    }
}

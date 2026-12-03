import Foundation
import Observation

/// Smart Care: one place to see and clean what the latest scan found, across modules.
///
/// When a new scan result arrives, items rated Safe are checked automatically. Everything else
/// is listed unchecked. After that the checkboxes are the user's: refreshing the report (for
/// example after items move to the Trash) never checks anything again.
@Observable
@MainActor
final class SmartCareViewModel {
    typealias Item = RuleCleanupReport.Item

    struct RefreshKey: Hashable {
        let resultID: UUID
        let root: ObjectIdentifier
    }

    private(set) var report: SmartCareReport?
    private(set) var isWorking = false
    private(set) var failureMessage: String?
    private(set) var runningApps: [String: String] = [:]

    let selection: FileSelectionModel
    private let homeDirectory: URL
    private let runningApplications: any RunningApplicationsProviding
    @ObservationIgnored private var itemsByPath: [String: Item] = [:]
    /// The scan result whose Safe items were checked automatically.
    @ObservationIgnored private var preselectedResultID: UUID?

    init(selection: FileSelectionModel, homeDirectory: URL, runningApplications: any RunningApplicationsProviding) {
        self.selection = selection
        self.homeDirectory = homeDirectory
        self.runningApplications = runningApplications
    }

    func refreshKey(for result: ScanResult) -> RefreshKey {
        RefreshKey(resultID: result.id, root: ObjectIdentifier(result.root))
    }

    func refresh(for result: ScanResult, now: Date = Date()) async {
        isWorking = true
        failureMessage = nil
        if report?.resultID != result.id {
            report = nil
            itemsByPath = [:]
        }
        runningApps = runningApplications.runningApplications()
        do {
            let report = try await SmartCareReport.build(result: result, homeDirectory: homeDirectory, now: now)
            guard !Task.isCancelled else { return }
            self.report = report
            itemsByPath = Dictionary(report.ruleItems.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            if preselectedResultID != result.id {
                preselectedResultID = result.id
                selection.select(report.recommendedItems.map(\.selectedItem))
            }
            isWorking = false
        } catch is CancellationError {
            // A newer refresh has started, or the view went away.
        } catch {
            failureMessage = error.localizedDescription
            isWorking = false
        }
    }

    /// The report, if it was built from `result`. A report from an earlier scan is never shown.
    func report(for result: ScanResult) -> SmartCareReport? {
        report?.resultID == result.id ? report : nil
    }

    func runningAppName(for item: Item) -> String? {
        item.appBundleIDs.lazy.compactMap { self.runningApps[$0] }.first
    }

    /// Checks every item rated Safe again, for example after unchecking too much.
    func checkRecommended() {
        guard let report else { return }
        selection.select(report.recommendedItems.map(\.selectedItem))
    }

    /// Notes for the Trash review, the same as in the Smart Junk Cleaner and Developer Cleanup.
    /// Large files aren't explained by a rule, so they get the general warnings.
    func advice(for selected: [SelectedItem]) -> CleanupAdvice {
        runningApps = runningApplications.runningApplications()
        return RuleCleanupViewModel.advice(for: selected.compactMap { itemsByPath[$0.path] }, runningApps: runningApps)
    }
}

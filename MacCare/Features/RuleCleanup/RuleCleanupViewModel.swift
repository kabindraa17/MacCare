import Foundation
import Observation

/// A cleanup module driven by rules: the Smart Junk Cleaner or Developer Cleanup.
enum RuleCleanupModule: Sendable {
    case junk
    case developer

    var rules: [CleanupRule] {
        switch self {
        case .junk: CleanupRuleSet.junk
        case .developer: CleanupRuleSet.developer
        }
    }

    /// Rules of the other module. Developer files are listed only in Developer Cleanup, even when
    /// they're caches.
    var claimedElsewhere: [CleanupRule] {
        switch self {
        case .junk: CleanupRuleSet.developer
        case .developer: []
        }
    }

    var source: CleanupSource {
        switch self {
        case .junk: .junkCleaner
        case .developer: .developerCleanup
        }
    }

    var sidebarItem: SidebarItem {
        switch self {
        case .junk: .smartJunk
        case .developer: .developerCleanup
        }
    }
}

/// Finds items matching a module's rules in the latest scan result. The report is built from the
/// scan tree alone, so it's quick and reads nothing from disk. It's rebuilt whenever the result
/// changes, for example after items move to the Trash.
@Observable
@MainActor
final class RuleCleanupViewModel {
    typealias Item = RuleCleanupReport.Item

    struct RefreshKey: Hashable {
        let resultID: UUID
        let root: ObjectIdentifier
    }

    let module: RuleCleanupModule
    private(set) var report: RuleCleanupReport?
    private(set) var isWorking = false
    private(set) var failureMessage: String?
    /// Running apps, keyed by bundle identifier. Updated with the report and before each review.
    private(set) var runningApps: [String: String] = [:]
    /// Groups the user collapsed.
    var collapsedGroups: Set<String> = []
    /// Highlighted rows, for Quick Look and context menus. Checked items live in the selection model.
    var tableSelection: Set<Item.ID> = []

    private let homeDirectory: URL
    private let runningApplications: any RunningApplicationsProviding
    @ObservationIgnored private var itemsByPath: [String: Item] = [:]

    init(module: RuleCleanupModule, homeDirectory: URL, runningApplications: any RunningApplicationsProviding) {
        self.module = module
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
            tableSelection = []
        }
        runningApps = runningApplications.runningApplications()
        do {
            let report = try await RuleCleanupReport.build(
                result: result, rules: module.rules, homeDirectory: homeDirectory,
                claimedElsewhere: module.claimedElsewhere, now: now
            )
            guard !Task.isCancelled else { return }
            self.report = report
            itemsByPath = Dictionary(report.items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            tableSelection.formIntersection(itemsByPath.keys)
            isWorking = false
        } catch is CancellationError {
            // A newer refresh has started, or the view went away.
        } catch {
            failureMessage = error.localizedDescription
            isWorking = false
        }
    }

    /// The report, if it was built from `result`. A report from an earlier scan is never shown.
    func report(for result: ScanResult) -> RuleCleanupReport? {
        report?.resultID == result.id ? report : nil
    }

    func item(atPath path: String) -> Item? {
        itemsByPath[path]
    }

    /// The name of a running app that uses `item`, if any.
    func runningAppName(for item: Item) -> String? {
        item.appBundleIDs.lazy.compactMap { self.runningApps[$0] }.first
    }

    func isExpanded(_ group: RuleCleanupReport.Group) -> Bool {
        !collapsedGroups.contains(group.id)
    }

    func setExpanded(_ group: RuleCleanupReport.Group, _ expanded: Bool) {
        if expanded {
            collapsedGroups.remove(group.id)
        } else {
            collapsedGroups.insert(group.id)
        }
    }

    /// Items with exactly this rating.
    func items(rated safety: CleanupSafety) -> [Item] {
        report?.items.filter { $0.safety == safety } ?? []
    }

    /// Notes for the Trash review: running apps that use the items, and items rated Caution.
    /// Rule-explained items skip the general Library and hidden-item warnings.
    func advice(for selected: [SelectedItem]) -> CleanupAdvice {
        runningApps = runningApplications.runningApplications()
        return Self.advice(for: selected.compactMap { itemsByPath[$0.path] }, runningApps: runningApps)
    }

    /// Review notes for rule-found items: running apps that use them, and items rated Caution.
    static func advice(for items: [Item], runningApps: [String: String]) -> CleanupAdvice {
        var notes: [String] = []

        var running: [String] = []
        for item in items {
            if let name = item.appBundleIDs.lazy.compactMap({ runningApps[$0] }).first, !running.contains(name) {
                running.append(name)
            }
        }
        if !running.isEmpty {
            let names = ListFormatter.localizedString(byJoining: running.map { "“\($0)”" })
            notes.append("\(names) \(running.count == 1 ? "is" : "are") running. Quit \(running.count == 1 ? "it" : "them") first, so \(running.count == 1 ? "it doesn't" : "they don't") recreate or keep using these files.")
        }

        let caution = items.filter { $0.safety == .caution }
        if !caution.isEmpty {
            notes.append("\(caution.count) selected item\(caution.count == 1 ? " is" : "s are") rated Caution. \(CleanupSafety.caution.summary)")
        }
        return CleanupAdvice(notes: notes, explainedPaths: Set(items.map(\.path)))
    }
}

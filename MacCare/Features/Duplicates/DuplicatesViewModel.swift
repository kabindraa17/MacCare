import Foundation
import Observation

/// Finds identical files in the latest scan result and manages which copies are checked.
///
/// Checking always leaves at least one copy in each group unchecked, and the cleanup engine checks
/// again, right before moving each file, that another copy still exists unchanged.
@Observable
@MainActor
final class DuplicatesViewModel {
    enum Phase {
        case idle
        case searching(resultID: UUID, DuplicateSearchProgress)
        case finished(DuplicateReport)
        case failed(resultID: UUID, message: String)
        case cancelled(resultID: UUID)
    }

    var criteria = DuplicateSearchCriteria()
    private(set) var phase: Phase = .idle
    /// Groups the user collapsed.
    var collapsedGroups: Set<String> = []
    /// Highlighted rows, for Quick Look and context menus. Checked files live in `selection`.
    var tableSelection: Set<DuplicateFile.ID> = []
    /// Which copy automatic selection keeps.
    var keepRule: DuplicateKeepRule = .newest

    let selection: FileSelectionModel
    private let finder: any DuplicateFinding
    private let homeDirectory: URL
    /// Reports when a search ends, for VoiceOver.
    @ObservationIgnored var announce: (String) -> Void = { _ in }
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Identifies the current search. A search that was replaced or reset never updates the phase.
    @ObservationIgnored private var searchToken = UUID()
    @ObservationIgnored private var groupIndexByPath: [String: Int] = [:]

    init(selection: FileSelectionModel, finder: any DuplicateFinding, homeDirectory: URL) {
        self.selection = selection
        self.finder = finder
        self.homeDirectory = homeDirectory
    }

    var isSearching: Bool {
        if case .searching = phase { return true }
        return false
    }

    /// The report, if it was made from `result`. Results from an earlier scan are never shown.
    func report(for result: ScanResult) -> DuplicateReport? {
        if case .finished(let report) = phase, report.resultID == result.id { return report }
        return nil
    }

    /// The phase as it applies to `result`. Anything from an earlier scan counts as idle.
    func phase(for result: ScanResult) -> Phase {
        switch phase {
        case .idle: return .idle
        case .searching(let id, _), .failed(let id, _), .cancelled(let id):
            return id == result.id ? phase : .idle
        case .finished(let report):
            return report.resultID == result.id ? phase : .idle
        }
    }

    /// When the current search finished, if it found any duplicates. A new scan clears them, so
    /// automatic scans wait a while after this.
    var resultsDate: Date? {
        if case .finished(let report) = phase, !report.groups.isEmpty { return report.generatedAt }
        return nil
    }

    /// The search options differ from the ones the current report used.
    func optionsChanged(since report: DuplicateReport) -> Bool {
        report.criteria != criteria
    }

    // MARK: - Searching

    /// Compares files from `result`. Reads file contents, so it can take a while; it can be stopped.
    func start(for result: ScanResult) {
        guard !isSearching else { return }
        let criteria = criteria
        let finder = finder
        let homeDirectory = homeDirectory
        let resultID = result.id
        selection.clear()
        tableSelection = []
        groupIndexByPath = [:]
        let token = UUID()
        searchToken = token
        phase = .searching(resultID: resultID, DuplicateSearchProgress(stage: .sampling, filesDone: 0, fileTotal: 0, bytesDone: 0, byteTotal: 0, currentName: ""))

        let (stream, continuation) = AsyncStream.makeStream(of: DuplicateSearchProgress.self, bufferingPolicy: .bufferingNewest(1))
        Task { [weak self] in
            for await progress in stream {
                guard let self, self.searchToken == token, case .searching = self.phase else { continue }
                self.phase = .searching(resultID: resultID, progress)
            }
        }

        searchTask = Task { [weak self] in
            defer { continuation.finish() }
            do {
                let sizeGroups = try await criteria.buildSizeGroups(from: result, homeDirectory: homeDirectory)
                let outcome = try await finder.findDuplicates(in: sizeGroups.groups) { continuation.yield($0) }
                let report = DuplicateReport(resultID: resultID, criteria: criteria, generatedAt: Date(), sizeGroups: sizeGroups, outcome: outcome)
                try Task.checkCancellation()
                guard let self, self.searchToken == token else { return }
                self.setReport(report)
                let groups = report.groups.count
                self.announce(groups == 0
                    ? "Duplicate search finished. No duplicates found."
                    : "Duplicate search finished. \(groups.formatted()) \(groups == 1 ? "group" : "groups") of duplicates found.")
            } catch is CancellationError {
                guard let self, self.searchToken == token else { return }
                self.phase = .cancelled(resultID: resultID)
                self.announce("Duplicate search cancelled.")
            } catch {
                guard let self, self.searchToken == token else { return }
                self.phase = .failed(resultID: resultID, message: error.localizedDescription)
                self.announce("Duplicate search failed.")
            }
        }
    }

    func cancel() {
        searchTask?.cancel()
    }

    /// Forgets results and stops any search, for example when a new scan starts.
    func reset() {
        searchTask?.cancel()
        searchToken = UUID()
        phase = .idle
        groupIndexByPath = [:]
        tableSelection = []
    }

    /// Waits for the current search, if any, to finish. Used by tests.
    func waitForSearch() async {
        await searchTask?.value
    }

    /// Updates the report after files were moved to the Trash, by any module. Groups left with
    /// one copy are no longer duplicates, so that copy is unchecked: it may now be the only one.
    func itemsWereRemoved(_ paths: [String]) {
        guard case .finished(let report) = phase else { return }
        let updated = report.removing(paths: paths)
        setReport(updated)
        let remaining = Set(updated.groups.flatMap { $0.files.map(\.path) })
        selection.deselect(paths: selection.items.keys.filter { !remaining.contains($0) })
        tableSelection.formIntersection(remaining)
    }

    private func setReport(_ report: DuplicateReport) {
        phase = .finished(report)
        var index: [String: Int] = [:]
        for (position, group) in report.groups.enumerated() {
            for file in group.files { index[file.path] = position }
        }
        groupIndexByPath = index
    }

    private var groups: [DuplicateGroup] {
        if case .finished(let report) = phase { return report.groups }
        return []
    }

    func group(containing path: String) -> DuplicateGroup? {
        groupIndexByPath[path].map { groups[$0] }
    }

    // MARK: - Checking copies

    func isChecked(_ file: DuplicateFile) -> Bool {
        selection.isSelected(file.path)
    }

    /// False when every other copy in the group is checked, so this one must stay.
    func canCheck(_ file: DuplicateFile, in group: DuplicateGroup) -> Bool {
        isChecked(file) || group.files.contains { $0.path != file.path && !isChecked($0) }
    }

    func setChecked(_ file: DuplicateFile, in group: DuplicateGroup, _ checked: Bool) {
        if checked {
            guard canCheck(file, in: group) else { return }
            selection.setSelected(file.selectedItem, true)
        } else {
            selection.setSelected(file.selectedItem, false)
        }
    }

    func checkedCount(in group: DuplicateGroup) -> Int {
        group.files.filter(isChecked).count
    }

    /// Checks every copy except the one `rule` keeps, in every group. Replaces the current checks.
    func checkExtraCopies(keeping rule: DuplicateKeepRule) {
        keepRule = rule
        selection.clear()
        selection.select(DuplicateSelection.extraCopies(in: groups, keeping: rule).map(\.selectedItem))
    }

    /// Checks the copies `rule` doesn't keep in one group, replacing that group's checks.
    func checkExtraCopies(in group: DuplicateGroup, keeping rule: DuplicateKeepRule) {
        selection.deselect(paths: group.files.map(\.path))
        selection.select(DuplicateSelection.extraCopies(in: [group], keeping: rule).map(\.selectedItem))
    }

    /// Keeps one copy: unchecks it and checks every other copy in its group.
    func keepOnly(_ file: DuplicateFile, in group: DuplicateGroup) {
        selection.setSelected(file.selectedItem, false)
        selection.select(group.files.filter { $0.path != file.path }.map(\.selectedItem))
    }

    /// In groups with a copy inside `folder`, checks the copies outside it. Adds to the current checks.
    func checkCopies(outside folder: String) {
        selection.select(DuplicateSelection.copies(outside: folder, in: groups).map(\.selectedItem))
    }

    /// In groups with a copy outside `folder`, checks the copies inside it. Adds to the current checks
    /// as long as each group keeps at least one copy unchecked.
    func checkCopies(inside folder: String) {
        let files = DuplicateSelection.copies(inside: folder, in: groups)
        for file in files {
            guard let group = group(containing: file.path) else { continue }
            setChecked(file, in: group, true)
        }
    }

    func uncheckAll(in group: DuplicateGroup) {
        selection.deselect(paths: group.files.map(\.path))
    }

    /// For the Trash review: the copies each file depends on.
    func advice(for items: [SelectedItem]) -> CleanupAdvice {
        DuplicateSelection.advice(for: items, groups: groups, fallbackRule: keepRule)
    }

    // MARK: - Groups

    func isExpanded(_ group: DuplicateGroup) -> Bool {
        !collapsedGroups.contains(group.id)
    }

    func setExpanded(_ group: DuplicateGroup, _ expanded: Bool) {
        if expanded {
            collapsedGroups.remove(group.id)
        } else {
            collapsedGroups.insert(group.id)
        }
    }

    static func sizeTitle(_ bytes: Int64) -> String {
        bytes <= 1 ? "Any Size" : "\(bytes.formattedBytes) or Larger"
    }
}

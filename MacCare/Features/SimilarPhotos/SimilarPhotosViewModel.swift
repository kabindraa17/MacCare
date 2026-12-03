import Foundation
import Observation

/// Finds photos that look alike in the latest scan result and manages which are checked.
///
/// Nothing is checked automatically: similar photos aren't identical, so only the user can say
/// which ones they no longer need. "Check All but the Best" is one click away.
@Observable
@MainActor
final class SimilarPhotosViewModel {
    enum Phase {
        case idle
        case searching(resultID: UUID, SimilarPhotoProgress)
        case finished(SimilarPhotoReport)
        case failed(resultID: UUID, message: String)
        case cancelled(resultID: UUID)
    }

    var criteria = SimilarPhotoCriteria()
    private(set) var phase: Phase = .idle

    let selection: FileSelectionModel
    private let finder: any SimilarPhotoFinding
    private let homeDirectory: URL
    /// Reports when a search ends, for VoiceOver.
    @ObservationIgnored var announce: (String) -> Void = { _ in }
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Identifies the current search. A search that was replaced or reset never updates the phase.
    @ObservationIgnored private var searchToken = UUID()

    init(selection: FileSelectionModel, finder: any SimilarPhotoFinding, homeDirectory: URL) {
        self.selection = selection
        self.finder = finder
        self.homeDirectory = homeDirectory
    }

    /// When the current search finished, if it found any similar photos. A new scan clears them,
    /// so automatic scans wait a while after this.
    var resultsDate: Date? {
        if case .finished(let report) = phase, !report.groups.isEmpty { return report.generatedAt }
        return nil
    }

    var isSearching: Bool {
        if case .searching = phase { return true }
        return false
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

    var report: SimilarPhotoReport? {
        if case .finished(let report) = phase { return report }
        return nil
    }

    // MARK: - Searching

    /// Reads the images in `result` and groups those that look alike. It can be stopped.
    func start(for result: ScanResult) {
        guard !isSearching else { return }
        let criteria = criteria
        let finder = finder
        let homeDirectory = homeDirectory
        let resultID = result.id
        selection.clear()
        let token = UUID()
        searchToken = token
        phase = .searching(resultID: resultID, SimilarPhotoProgress(done: 0, total: 0, currentName: ""))

        let (stream, continuation) = AsyncStream.makeStream(of: SimilarPhotoProgress.self, bufferingPolicy: .bufferingNewest(1))
        Task { [weak self] in
            for await progress in stream {
                guard let self, self.searchToken == token, case .searching = self.phase else { continue }
                self.phase = .searching(resultID: resultID, progress)
            }
        }

        searchTask = Task { [weak self] in
            defer { continuation.finish() }
            do {
                let candidates = try await criteria.buildCandidates(from: result, homeDirectory: homeDirectory)
                let outcome = try await finder.fingerprints(of: candidates) { continuation.yield($0) }
                let report = try await Self.makeReport(resultID: resultID, criteria: criteria, candidates: candidates, outcome: outcome)
                try Task.checkCancellation()
                guard let self, self.searchToken == token else { return }
                self.phase = .finished(report)
                let groups = report.groups.count
                self.announce(groups == 0
                    ? "Similar photo search finished. No similar photos found."
                    : "Similar photo search finished. \(groups.formatted()) \(groups == 1 ? "group" : "groups") found.")
            } catch is CancellationError {
                guard let self, self.searchToken == token else { return }
                self.phase = .cancelled(resultID: resultID)
                self.announce("Similar photo search cancelled.")
            } catch {
                guard let self, self.searchToken == token else { return }
                self.phase = .failed(resultID: resultID, message: error.localizedDescription)
                self.announce("Similar photo search failed.")
            }
        }
    }

    /// Groups the fingerprints off the main actor: comparing every pair takes a moment for
    /// large photo collections.
    @concurrent
    private static func makeReport(
        resultID: UUID, criteria: SimilarPhotoCriteria, candidates: [SimilarPhotoCandidate], outcome: SimilarPhotoOutcome
    ) async throws -> SimilarPhotoReport {
        try SimilarPhotoReport(resultID: resultID, criteria: criteria, generatedAt: Date(), candidates: candidates, outcome: outcome)
    }

    func cancel() {
        searchTask?.cancel()
    }

    /// Forgets results and stops any search, for example when a new scan starts.
    func reset() {
        searchTask?.cancel()
        searchToken = UUID()
        phase = .idle
    }

    /// Waits for the current search, if any, to finish. Used by tests.
    func waitForSearch() async {
        await searchTask?.value
    }

    /// Updates the report after files were moved to the Trash, by any module.
    func itemsWereRemoved(_ paths: [String]) {
        guard case .finished(let report) = phase else { return }
        let updated = report.removing(paths: paths)
        phase = .finished(updated)
        let remaining = Set(updated.groups.flatMap { $0.photos.map(\.path) })
        selection.deselect(paths: selection.items.keys.filter { !remaining.contains($0) })
    }

    // MARK: - Checking

    /// Checks every photo except the best one in each group.
    func checkAllButBest() {
        guard let report else { return }
        selection.select(report.groups.flatMap { $0.others.map(\.selectedItem) })
    }

    func checkAllButBest(in group: SimilarPhotoGroup) {
        selection.select(group.others.map(\.selectedItem))
    }

    func uncheckAll(in group: SimilarPhotoGroup) {
        selection.deselect(paths: group.photos.map(\.path))
    }

    /// Notes for the Trash review: similar isn't identical, and whole groups were checked.
    func advice(for selected: [SelectedItem]) -> CleanupAdvice {
        guard let report else { return CleanupAdvice() }
        let checked = Set(selected.map(\.path))
        let inGroups = report.groups.filter { group in group.photos.contains { checked.contains($0.path) } }
        guard !inGroups.isEmpty else { return CleanupAdvice() }

        var notes = ["Similar photos aren't identical copies. Make sure the photos you keep are the versions you want."]
        let whole = inGroups.filter { group in group.photos.allSatisfy { checked.contains($0.path) } }
        if !whole.isEmpty {
            notes.append("You checked every photo in \(whole.count) \(whole.count == 1 ? "group" : "groups"), so none of \(whole.count == 1 ? "its" : "their") photos will be kept.")
        }
        return CleanupAdvice(notes: notes)
    }
}

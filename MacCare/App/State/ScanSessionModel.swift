import Foundation
import Observation

/// Runs one scan at a time and publishes its progress and result to the UI.
@Observable
@MainActor
final class ScanSessionModel {
    enum Phase {
        case idle
        case scanning(ScanLocation, ScanProgress)
        case completed(ScanLocation, ScanResult)
        case cancelled(ScanLocation)
        case failed(ScanLocation, message: String)
    }

    private(set) var phase: Phase = .idle
    /// Recent summaries, newest first. These persist across launches; full results don't.
    private(set) var recentSummaries: [ScanSummary] = []
    /// What changed between the latest scan and the previous scan of the same folder.
    private(set) var comparison: ScanComparison?
    /// The previous scan's folder sizes, so the comparison can be redone after a cleanup.
    @ObservationIgnored private var comparisonBase: FolderSnapshot?
    var options = ScanOptions()
    /// Reports when a scan ends, for VoiceOver.
    @ObservationIgnored var announce: (String) -> Void = { _ in }

    private let useCase: ScanLocationUseCase
    private let summaries: any ScanSummaryRepository
    private let snapshots: (any FolderSnapshotRepository)?
    private let errors: ErrorCenter
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    init(
        useCase: ScanLocationUseCase,
        summaries: any ScanSummaryRepository,
        snapshots: (any FolderSnapshotRepository)? = nil,
        errors: ErrorCenter
    ) {
        self.useCase = useCase
        self.summaries = summaries
        self.snapshots = snapshots
        self.errors = errors
    }

    /// The comparison for the latest scan, if it's still the latest.
    var latestComparison: ScanComparison? {
        guard let comparison, comparison.scanID == lastSummary?.id else { return nil }
        return comparison
    }

    var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    var lastSummary: ScanSummary? { recentSummaries.first }

    func loadSummaries() async {
        do {
            recentSummaries = try await summaries.loadRecent()
        } catch {
            errors.present("Couldn't Load Previous Scans", error)
        }
        await loadComparison()
    }

    /// Compares the latest scan with the one before it, from saved folder sizes.
    private func loadComparison() async {
        guard let snapshots, let latest = lastSummary, let locationID = latest.locationID else { return }
        do {
            let saved = try await snapshots.snapshots(for: locationID)
            // The snapshot must match the summary as it is now, including any cleanups since the
            // scan, or the card would disagree with the rest of the Dashboard.
            guard saved.count >= 2, saved[0].id == latest.id, saved[0].totalSize == latest.allocatedSize else { return }
            comparisonBase = saved[1]
            comparison = ScanComparison(previous: saved[1], current: saved[0])
        } catch {
            // Comparisons are a nice-to-have; the Dashboard says it has nothing to compare.
        }
    }

    func start(_ location: ScanLocation) {
        guard !isScanning else { return }
        // Cancelling brings these results back, so stopping a scan never leaves every feature empty.
        let previousResult: Phase? = if case .completed = phase { phase } else { nil }
        phase = .scanning(location, .zero)

        // Keep only the newest progress value so a slow UI never builds up a backlog.
        let (stream, continuation) = AsyncStream.makeStream(of: ScanProgress.self, bufferingPolicy: .bufferingNewest(1))
        Task { [weak self] in
            for await progress in stream {
                guard let self, case .scanning(let scanning, _) = self.phase, scanning.id == location.id else { continue }
                self.phase = .scanning(location, progress)
            }
        }

        let useCase = useCase
        let options = options
        scanTask = Task { [weak self] in
            defer { continuation.finish() }
            do {
                let outcome = try await useCase.execute(location: location, options: options) { continuation.yield($0) }
                guard let self else { return }
                self.phase = .completed(location, outcome.result)
                self.comparison = outcome.comparison
                self.comparisonBase = outcome.previousSnapshot
                let root = outcome.result.root
                self.announce("Scan of \(location.displayName) finished. \(root.fileCount.formatted()) \(root.fileCount == 1 ? "file" : "files"), \(root.allocatedSize.formattedBytes).")
                self.recentSummaries.removeAll { $0.id == outcome.summary.id }
                self.recentSummaries.insert(outcome.summary, at: 0)
                if let warning = outcome.persistenceWarning {
                    self.errors.present(title: "Scan Finished, but Its Summary Wasn't Saved", message: warning)
                }
            } catch is CancellationError {
                if let previousResult {
                    self?.phase = previousResult
                    self?.announce("Scan of \(location.displayName) cancelled. Showing the previous results.")
                } else {
                    self?.phase = .cancelled(location)
                    self?.announce("Scan of \(location.displayName) cancelled.")
                }
            } catch {
                self?.phase = .failed(location, message: error.localizedDescription)
                self?.announce("Scan of \(location.displayName) failed.")
            }
        }
    }

    /// Updates the current result after items were moved to the Trash, so sizes stay accurate
    /// without a rescan. Paths outside the scanned folder are ignored.
    func applyRemoval(ofPaths paths: [String]) {
        guard case .completed(let location, let result) = phase else { return }
        let updated = result.removing(paths: paths)
        guard updated.root !== result.root else { return }
        phase = .completed(location, updated)

        let summary = ScanSummary(result: updated, locationID: location.id)
        if let index = recentSummaries.firstIndex(where: { $0.id == summary.id }) {
            recentSummaries[index] = summary
        }
        // Folder sizes follow the cleanup too, so the comparison matches the rest of the Dashboard,
        // now and after relaunching.
        let snapshot = FolderSnapshot(result: updated, locationID: location.id)
        if let comparisonBase, comparison?.scanID == updated.id {
            comparison = ScanComparison(previous: comparisonBase, current: snapshot)
        }
        let summaries = summaries
        let snapshots = snapshots
        let errors = errors
        Task {
            do {
                try await summaries.save(summary)
            } catch {
                errors.present("Couldn't Update the Scan Summary", error)
            }
            do {
                try await snapshots?.save(snapshot)
            } catch {
                // The next launch notices the mismatch and leaves the comparison out.
            }
        }
    }

    func cancel() {
        scanTask?.cancel()
    }

    /// Waits for the current scan, if any, to finish. Used by tests.
    func waitForCurrentScan() async {
        await scanTask?.value
    }
}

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
    var options = ScanOptions()

    private let useCase: ScanLocationUseCase
    private let summaries: any ScanSummaryRepository
    private let errors: ErrorCenter
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    init(useCase: ScanLocationUseCase, summaries: any ScanSummaryRepository, errors: ErrorCenter) {
        self.useCase = useCase
        self.summaries = summaries
        self.errors = errors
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
    }

    func start(_ location: ScanLocation) {
        guard !isScanning else { return }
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
                self.recentSummaries.removeAll { $0.id == outcome.summary.id }
                self.recentSummaries.insert(outcome.summary, at: 0)
                if let warning = outcome.persistenceWarning {
                    self.errors.present(title: "Scan Finished, but Its Summary Wasn't Saved", message: warning)
                }
            } catch is CancellationError {
                self?.phase = .cancelled(location)
            } catch {
                self?.phase = .failed(location, message: error.localizedDescription)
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

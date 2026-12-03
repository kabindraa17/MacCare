import Foundation
import os

/// Scans a saved location: gets the folder through the access registry (which keeps sandbox
/// access open for later file actions), runs the scanner, and records a summary. With a snapshot
/// repository it also saves the folder sizes and compares them with the previous scan.
struct ScanLocationUseCase: Sendable {
    struct Outcome: Sendable {
        let result: ScanResult
        let summary: ScanSummary
        /// Set when the scan succeeded but its summary couldn't be saved. The scan result is still valid.
        let persistenceWarning: String?
        /// What changed since the previous scan of the same location, if there was one.
        var comparison: ScanComparison? = nil
        /// The previous scan's folder sizes, kept so the comparison can be redone after a cleanup.
        var previousSnapshot: FolderSnapshot? = nil
    }

    let scanner: any FileSystemScanning
    let access: any LocationAccessProviding
    let summaries: any ScanSummaryRepository
    var snapshots: (any FolderSnapshotRepository)? = nil

    func execute(
        location: ScanLocation,
        options: ScanOptions,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> Outcome {
        let root = try await access.rootURL(for: location)
        let result = try await scanner.scan(root: root, options: options, progress: progress)
        let summary = ScanSummary(result: result, locationID: location.id)

        var warning: String?
        do {
            try await summaries.save(summary)
        } catch {
            Logger.persistence.error("Saving scan summary failed: \(error.localizedDescription, privacy: .public)")
            warning = error.localizedDescription
        }
        let previous = await compareAndSave(result: result, location: location)
        return Outcome(
            result: result, summary: summary, persistenceWarning: warning,
            comparison: previous?.comparison, previousSnapshot: previous?.snapshot
        )
    }

    /// Saves this scan's folder sizes and compares them with the previous scan of the location.
    /// A comparison is a nice-to-have, so failures are logged, not shown.
    private func compareAndSave(result: ScanResult, location: ScanLocation) async -> (snapshot: FolderSnapshot, comparison: ScanComparison)? {
        guard let snapshots else { return nil }
        let snapshot = FolderSnapshot(result: result, locationID: location.id)
        do {
            let previous = try await snapshots.snapshots(for: location.id)
                .first { $0.id != snapshot.id && $0.scannedAt < snapshot.scannedAt }
            try await snapshots.save(snapshot)
            return previous.map { ($0, ScanComparison(previous: $0, current: snapshot)) }
        } catch {
            Logger.persistence.error("Saving folder sizes failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

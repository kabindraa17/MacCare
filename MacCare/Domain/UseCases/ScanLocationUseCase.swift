import Foundation
import os

/// Scans a saved location: resolves its bookmark, holds security-scoped access for the duration
/// of the scan, runs the scanner, and records a summary.
struct ScanLocationUseCase: Sendable {
    struct Outcome: Sendable {
        let result: ScanResult
        let summary: ScanSummary
        /// Set when the scan succeeded but its summary couldn't be saved. The scan result is still valid.
        let persistenceWarning: String?
    }

    let scanner: any FileSystemScanning
    let locations: any ScanLocationRepository
    let summaries: any ScanSummaryRepository

    func execute(
        location: ScanLocation,
        options: ScanOptions,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> Outcome {
        let access = try await locations.beginAccess(to: location)
        defer { access.stop() }

        let result = try await scanner.scan(root: access.url, options: options, progress: progress)
        let summary = ScanSummary(result: result, locationID: location.id)

        var warning: String?
        do {
            try await summaries.save(summary)
        } catch {
            Logger.persistence.error("Saving scan summary failed: \(error.localizedDescription, privacy: .public)")
            warning = error.localizedDescription
        }
        return Outcome(result: result, summary: summary, persistenceWarning: warning)
    }
}

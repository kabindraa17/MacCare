import Foundation

/// Persists the folders the user granted access to and turns them back into accessible URLs.
protocol ScanLocationRepository: Sendable {
    func loadLocations() async throws -> [ScanLocation]
    /// Adds a folder the user just selected. Returns the existing entry if the path is already saved.
    func addLocation(for url: URL) async throws -> ScanLocation
    /// Forgets a folder. This only removes MacCare's saved access; it never touches the folder.
    func removeLocation(id: UUID) async throws
    /// Resolves the bookmark and starts security-scoped access. Callers must call `stop()` when done.
    func beginAccess(to location: ScanLocation) async throws -> SecurityScopedAccess
}

/// Stores a record of every item MacCare tried to move to the Trash.
protocol CleanupHistoryRepository: Sendable {
    func loadAll() async throws -> [CleanupRecord]
    func append(_ records: [CleanupRecord]) async throws
}

/// Stores compact summaries of completed scans, newest first.
protocol ScanSummaryRepository: Sendable {
    func loadRecent() async throws -> [ScanSummary]
    func save(_ summary: ScanSummary) async throws
}

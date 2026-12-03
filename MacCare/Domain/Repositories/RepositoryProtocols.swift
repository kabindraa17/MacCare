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
    /// Notes that these trashed items were put back where they came from.
    func markRestored(_ ids: Set<UUID>, on date: Date) async throws
    /// Forgets records made before `date`. Returns how many were removed. Only records are removed.
    @discardableResult
    func removeRecords(before date: Date) async throws -> Int
    /// Forgets every record. Items in the Trash aren't affected.
    func removeAll() async throws
}

/// Stores the user's settings.
protocol PreferencesRepository: Sendable {
    func load() async throws -> UserPreferences
    func save(_ preferences: UserPreferences) async throws
}

/// Folders the user protected in Settings. The cleanup engine reads them before every cleanup, so
/// a protected folder is never moved to the Trash, whichever feature selected it.
protocol ProtectedFoldersProviding: Sendable {
    func protectedFolders() async -> [String]
}

/// Stores compact summaries of completed scans, newest first.
protocol ScanSummaryRepository: Sendable {
    func loadRecent() async throws -> [ScanSummary]
    func save(_ summary: ScanSummary) async throws
}

/// Stores the folder sizes of recent scans, so a scan can be compared with the one before it.
protocol FolderSnapshotRepository: Sendable {
    /// Snapshots of one scan location, newest first.
    func snapshots(for locationID: UUID) async throws -> [FolderSnapshot]
    func save(_ snapshot: FolderSnapshot) async throws
}

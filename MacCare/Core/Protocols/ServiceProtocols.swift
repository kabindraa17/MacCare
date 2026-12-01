import Foundation

/// Walks a directory tree and measures it. Implementations must run off the main actor,
/// honor task cancellation, and record per-item failures instead of aborting.
protocol FileSystemScanning: Sendable {
    func scan(
        root: URL,
        options: ScanOptions,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> ScanResult
}

/// Reads capacity information for a volume.
protocol VolumeInfoProviding: Sendable {
    func volumeInfo(for url: URL) throws -> VolumeInfo
}

/// Presents the system folder picker. Choosing a folder there is how the sandbox grants access.
@MainActor
protocol FolderPicking {
    func pickFolders(prompt: String, message: String, startingAt directory: URL?) async -> [URL]
}

/// Keeps sandbox access open for scan locations while the app runs, so Quick Look, Open and
/// Move to Trash keep working after a scan finishes.
protocol LocationAccessProviding: Sendable {
    /// The location's folder URL, with security-scoped access started if needed.
    func rootURL(for location: ScanLocation) async throws -> URL
    /// Root URLs of every location with access open right now.
    func activeRoots() async -> [URL]
    func revokeAccess(to locationID: UUID) async
}

/// Lists one directory without descending into it.
protocol DirectoryListing: Sendable {
    func list(_ directory: URL, includeHidden: Bool) async throws -> DirectoryContents
}

/// Measures the total size of a folder's contents. Must honor task cancellation.
protocol FolderSizing: Sendable {
    func size(of directory: URL) async throws -> FolderSize
}

/// Reads detailed metadata for the inspector.
protocol FileMetadataReading: Sendable {
    func metadata(for url: URL) throws -> FileMetadata
}

/// Moves a single item to the Trash. Isolated behind a protocol so tests never touch the real Trash.
protocol TrashOperation: Sendable {
    /// Returns the item's new location in the Trash, if macOS reports it.
    func moveToTrash(_ url: URL) throws -> URL?
}

/// Runs a confirmed cleanup plan: validates each item again and moves it to the Trash.
protocol FileCleaning: Sendable {
    func execute(_ plan: CleanupPlan, progress: @escaping @Sendable (CleanupProgress) -> Void) async -> CleanupReport
}

/// Finder and system integration for files.
@MainActor
protocol FileActionsPerforming {
    /// Opens with the default app. Returns false if macOS couldn't open it.
    func open(_ url: URL) -> Bool
    func revealInFinder(_ urls: [URL])
    /// Opens the enclosing folder in Finder. Returns false on failure.
    func openContainingFolder(_ url: URL) -> Bool
    func copyPaths(_ urls: [URL])
}

/// Finds files with identical contents. Implementations read file contents, must run off the main
/// actor, honor task cancellation, and leave out any file that changes while it's being compared.
protocol DuplicateFinding: Sendable {
    /// - Parameter sizeGroups: Files grouped by size. Only files in the same group are compared.
    func findDuplicates(
        in sizeGroups: [[DuplicateCandidate]],
        progress: @escaping @Sendable (DuplicateSearchProgress) -> Void
    ) async throws -> DuplicateSearchOutcome
}

/// Reports which apps are running, so cleanup can warn before removing a running app's files.
@MainActor
protocol RunningApplicationsProviding {
    /// Names of running apps, keyed by bundle identifier.
    func runningApplications() -> [String: String]
}

/// Asks macOS whether an app is installed anywhere on this Mac.
@MainActor
protocol ApplicationLookup {
    func isInstalled(bundleIdentifier: String) -> Bool
}

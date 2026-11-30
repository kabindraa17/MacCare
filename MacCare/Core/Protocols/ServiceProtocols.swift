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

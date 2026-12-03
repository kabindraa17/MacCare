import FileProvider
import Foundation

/// Reads whether a file is stored in iCloud (or another cloud service) and where it stands.
protocol CloudStatusReading: Sendable {
    /// What macOS reports about a downloaded cloud file now, or `nil` for a file that isn't in the
    /// cloud, isn't downloaded, or can't be read.
    func snapshot(of url: URL) -> CloudFileSnapshot?
}

/// Removes the downloaded copy of a file that's stored in iCloud.
protocol CloudDownloadRemoving: Sendable {
    func removeDownload(of url: URL) throws
}

/// Reads the ubiquitous-item values macOS keeps for iCloud Drive and File Provider services.
/// Reading them never downloads anything.
struct CloudStatusReader: CloudStatusReading {
    private static let keys: Set<URLResourceKey> = [
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsUploadedKey,
        .ubiquitousItemIsUploadingKey, .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemUploadingErrorKey,
        .contentModificationDateKey, .fileSizeKey,
    ]

    func snapshot(of url: URL) -> CloudFileSnapshot? {
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: Self.keys), values.isUbiquitousItem == true else { return nil }
        // Only files with the latest version downloaded. Others take no space, or are being replaced.
        guard values.ubiquitousItemDownloadingStatus == .current else { return nil }
        return CloudFileSnapshot(
            state: Self.state(
                isUploaded: values.ubiquitousItemIsUploaded ?? false,
                isUploading: values.ubiquitousItemIsUploading ?? false,
                hasConflicts: values.ubiquitousItemHasUnresolvedConflicts ?? false,
                uploadError: values.ubiquitousItemUploadingError
            ),
            modificationDate: values.contentModificationDate,
            fileSize: values.fileSize.map(Int64.init)
        )
    }

    static func state(isUploaded: Bool, isUploading: Bool, hasConflicts: Bool, uploadError: (any Error)?) -> CloudFileState {
        if hasConflicts { return .conflict }
        if isUploading { return .uploading }
        if isUploaded { return .inCloud }
        return .notUploaded(reason: uploadError.map(reason))
    }

    /// Plain words for why a file isn't uploading.
    static func reason(_ error: any Error) -> String {
        let error = error as NSError
        if error.domain == NSFileProviderErrorDomain {
            switch NSFileProviderError.Code(rawValue: error.code) {
            case .insufficientQuota: return "Your iCloud storage is full"
            case .notAuthenticated: return "You're not signed in to iCloud"
            case .serverUnreachable: return "iCloud can't be reached"
            default: break
            }
        }
        return error.localizedDescription
    }
}

/// Removes downloads with `FileManager`. macOS refuses for files that aren't fully uploaded.
struct CloudDownloadRemover: CloudDownloadRemoving {
    func removeDownload(of url: URL) throws {
        try FileManager.default.evictUbiquitousItem(at: url)
    }
}

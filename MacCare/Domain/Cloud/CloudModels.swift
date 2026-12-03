import Foundation

/// Where a downloaded file stored in iCloud (or another cloud service) stands.
enum CloudFileState: Sendable, Hashable {
    /// Downloaded, and fully uploaded with no changes waiting. Removing the download frees its
    /// space, and the file stays in iCloud.
    case inCloud
    /// Changes are uploading now.
    case uploading
    /// Not uploaded, so this Mac has the only copy. `reason` says why, when macOS reports it.
    case notUploaded(reason: String?)
    /// Has versions that conflict, which you need to resolve first.
    case conflict

    var canRemoveDownload: Bool { self == .inCloud }

    var title: String {
        switch self {
        case .inCloud: "In iCloud"
        case .uploading: "Uploading"
        case .notUploaded(let reason): reason.map { "Not in iCloud: \($0)" } ?? "Not in iCloud yet"
        case .conflict: "Conflicting versions"
        }
    }

    /// Why its download can't be removed, for anything but `inCloud`.
    var explanation: String {
        switch self {
        case .inCloud: "It's fully uploaded, so removing the download frees its space. It stays in iCloud and downloads again when you open it."
        case .uploading: "Changes are still uploading. Wait for them to finish."
        case .notUploaded(let reason): (reason.map { "\($0). " } ?? "") + "This Mac has the only copy, so its download must stay."
        case .conflict: "It has conflicting versions. Open it to choose which to keep."
        }
    }
}

/// What macOS reports about a cloud file right now.
struct CloudFileSnapshot: Sendable, Hashable {
    let state: CloudFileState
    let modificationDate: Date?
    let fileSize: Int64?
}

/// A downloaded cloud file from a scan.
struct CloudFile: Identifiable, Sendable, Hashable {
    let path: String
    let name: String
    let folderPath: String
    let allocatedSize: Int64
    let modificationDate: Date?
    /// The size macOS reported when the file was checked, to tell whether it changed since.
    let fileSize: Int64?
    let state: CloudFileState
    let isHidden: Bool

    var id: String { path }
    var url: URL { URL(filePath: path) }
}

/// Downloaded cloud files in a scan, at least `minimumSize` each.
struct CloudFilesReport: Sendable {
    let resultID: UUID
    let minimumSize: Int64
    var files: [CloudFile]
    /// Files of at least `minimumSize` that were checked.
    let checkedCount: Int

    var removable: [CloudFile] { files.filter(\.state.canRemoveDownload) }
    var removableBytes: Int64 { removable.reduce(0) { $0 + $1.allocatedSize } }
    var notUploaded: [CloudFile] {
        files.filter { if case .notUploaded = $0.state { true } else { false } }
    }
    var notUploadedBytes: Int64 { notUploaded.reduce(0) { $0 + $1.allocatedSize } }
    /// The reasons macOS gave for files not uploading, without repeats.
    var notUploadedReasons: [String] {
        var seen = Set<String>()
        return notUploaded.compactMap { file in
            if case .notUploaded(let reason?) = file.state, seen.insert(reason).inserted { return reason }
            return nil
        }
    }
}

/// What happened when MacCare tried to remove a file's download.
struct CloudRemovalResult: Identifiable, Sendable, Hashable {
    enum Outcome: Sendable, Hashable {
        case removed
        /// MacCare didn't try, for the reason given.
        case skipped(String)
        /// macOS didn't let MacCare remove it. Finder's Remove Download can.
        case notAllowed
        case failed(String)
    }

    let file: CloudFile
    let outcome: Outcome

    var id: String { file.id }
    var isRemoved: Bool { outcome == .removed }

    var message: String? {
        switch outcome {
        case .removed: nil
        case .skipped(let reason), .failed(let reason): reason
        case .notAllowed: "macOS didn't let MacCare remove the download."
        }
    }
}

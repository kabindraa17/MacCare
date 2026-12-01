import Foundation

/// Detailed information about one item, shown in the inspector.
struct FileMetadata: Sendable {
    let url: URL
    let name: String
    let kind: FileNode.Kind
    let typeDescription: String?
    let contentTypeIdentifier: String?
    let logicalSize: Int64?
    let allocatedSize: Int64?
    let creationDate: Date?
    let modificationDate: Date?
    /// Last-opened date. macOS doesn't update this reliably, so it's informational only.
    let accessDate: Date?
    let addedDate: Date?
    let isHidden: Bool
    let isLocked: Bool
    let posixPermissions: Int?
    let owner: String?
    let group: String?
    let hardLinkCount: Int?
    let fileIdentifier: UInt64?
    let volumeName: String?
    let symlinkDestination: String?
    let extendedAttributeNames: [String]
    /// Download sources recorded by macOS (`com.apple.metadata:kMDItemWhereFroms`).
    let whereFroms: [String]
    let isQuarantined: Bool

    /// Permissions in `ls -l` style, for example `rwxr-xr-x`.
    var permissionsString: String? {
        guard let mode = posixPermissions else { return nil }
        let symbols: [(Int, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x"),
        ]
        return String(symbols.map { mode & $0.0 != 0 ? $0.1 : "-" })
    }
}

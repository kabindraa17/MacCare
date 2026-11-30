import Foundation

/// One entry in a directory listing, as shown by the File Browser.
struct FileItem: Identifiable, Sendable, Hashable {
    let url: URL
    let name: String
    let kind: FileNode.Kind
    let category: FileCategory
    /// Localized kind, such as “PDF document” or “Folder”.
    let typeDescription: String?
    /// `nil` for folders. Folder sizes are measured separately.
    let logicalSize: Int64?
    let allocatedSize: Int64?
    let modificationDate: Date?
    let creationDate: Date?
    let isHidden: Bool
    let fileIdentifier: UInt64?

    var id: String { url.path }
    var isContainer: Bool { kind.isContainer }
}

/// The result of listing one directory.
struct DirectoryContents: Sendable {
    let items: [FileItem]
    /// Entries whose metadata couldn't be read. They're left out of `items`.
    let unreadableCount: Int
}

/// Total size of a folder's contents.
struct FolderSize: Sendable, Equatable {
    let allocatedSize: Int64
    let logicalSize: Int64
    let fileCount: Int
    /// Items inside the folder that couldn't be read, so the total may be low.
    let unreadableCount: Int

    var isComplete: Bool { unreadableCount == 0 }
}

import Foundation

/// Something in the Trash, as Finder shows it: an item directly inside the Trash folder.
struct TrashItem: Identifiable, Sendable, Hashable {
    let url: URL
    let kind: FileNode.Kind
    /// Identifies the item on disk, so MacCare can confirm it's still the same item before
    /// deleting it.
    let fileIdentifier: UInt64?
    /// When it was moved to the Trash.
    let trashedDate: Date?
    /// Files are measured when listed. Folders are measured afterwards, so this is `nil` until then.
    let allocatedSize: Int64?

    var id: String { url.path }
    var path: String { url.path }
    var name: String { url.lastPathComponent }
}

/// What MacCare found in the Trash.
enum TrashContents: Sendable {
    case items([TrashItem])
    /// macOS didn't let MacCare look inside. It protects the Trash, so this usually means Full Disk
    /// Access is off, or MacCare doesn't have access to the Home folder.
    case noAccess
    case failed(String)
}

/// The outcome of deleting one item for good.
struct PermanentDeletionResult: Identifiable, Sendable {
    enum Outcome: Sendable, Equatable {
        case deleted
        case failed(String)
    }

    let item: TrashItem
    let outcome: Outcome

    var id: String { item.id }
    var isDeleted: Bool { outcome == .deleted }
}

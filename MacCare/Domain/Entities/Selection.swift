import Foundation

/// What an item looked like when the user selected it. Before anything is moved to the Trash,
/// the item is checked against this snapshot so a file that was replaced or modified in the
/// meantime is never removed by mistake. Fields that are `nil` aren't checked.
struct FileIdentity: Sendable, Hashable, Codable {
    let path: String
    let kind: FileNode.Kind
    /// The file system's inode number, when known.
    let fileIdentifier: UInt64?
    /// Logical size, for files only. Folder contents change too often to compare.
    let logicalSize: Int64?
    /// Modification date, for files only. A folder's date changes whenever its entries do.
    let modificationDate: Date?
}

/// An item the user has checked, together with what's needed to display and validate it.
struct SelectedItem: Identifiable, Sendable, Hashable {
    let identity: FileIdentity
    let name: String
    let category: FileCategory
    /// Best known allocated size. Zero for folders that haven't been measured yet.
    let allocatedSize: Int64
    let isSizeKnown: Bool
    let isHidden: Bool

    var id: String { identity.path }
    var path: String { identity.path }
    var kind: FileNode.Kind { identity.kind }
    var url: URL { URL(filePath: identity.path, directoryHint: kind.isContainer ? .isDirectory : .notDirectory) }
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
}

extension SelectedItem {
    /// From a node in a scan result. Sizes come from the scan.
    init(node: FileNode, url: URL) {
        let isLeaf = !node.isContainer
        self.init(
            identity: FileIdentity(
                path: url.path,
                kind: node.kind,
                fileIdentifier: nil,
                logicalSize: isLeaf ? node.logicalSize : nil,
                modificationDate: isLeaf ? node.modificationDate : nil
            ),
            name: node.name,
            category: node.category,
            allocatedSize: node.allocatedSize,
            isSizeKnown: true,
            isHidden: node.flags.contains(.hidden)
        )
    }

    /// From a directory listing. Folder sizes are known only once measured.
    init(item: FileItem, measuredFolderSize: Int64?) {
        let isLeaf = !item.isContainer
        self.init(
            identity: FileIdentity(
                path: item.url.path,
                kind: item.kind,
                fileIdentifier: item.fileIdentifier,
                logicalSize: isLeaf ? item.logicalSize : nil,
                modificationDate: isLeaf ? item.modificationDate : nil
            ),
            name: item.name,
            category: item.category,
            allocatedSize: isLeaf ? (item.allocatedSize ?? 0) : (measuredFolderSize ?? 0),
            isSizeKnown: isLeaf ? item.allocatedSize != nil : measuredFolderSize != nil,
            isHidden: item.isHidden
        )
    }
}

enum SelectionMath {
    /// Splits items into those with no selected ancestor folder (`kept`) and those inside a selected
    /// folder (`nested`). Nested items move with their folder, so counting them again would
    /// double-count their size.
    static func topLevel(_ items: [SelectedItem]) -> (kept: [SelectedItem], nested: [SelectedItem]) {
        let containerPaths = Set(items.filter { $0.kind.isContainer }.map(\.path))
        guard !containerPaths.isEmpty else { return (items, []) }
        var kept: [SelectedItem] = []
        var nested: [SelectedItem] = []
        for item in items {
            if hasSelectedAncestor(item.path, in: containerPaths) {
                nested.append(item)
            } else {
                kept.append(item)
            }
        }
        return (kept, nested)
    }

    private static func hasSelectedAncestor(_ path: String, in containers: Set<String>) -> Bool {
        var current = (path as NSString).deletingLastPathComponent
        while !current.isEmpty {
            if containers.contains(current) { return true }
            if current == "/" { return false }
            current = (current as NSString).deletingLastPathComponent
        }
        return false
    }
}

/// Rules for selecting many items at once. They apply to the items the user is currently viewing.
enum BulkSelectionCriterion: Hashable, Sendable {
    case all
    /// Files only.
    case category(FileCategory)
    /// Files only. Lowercased, without the dot.
    case fileExtension(String)
    /// Files and folders whose size is known.
    case atLeast(bytes: Int64)
    /// Files only. Uses modification date; folder dates aren't meaningful for this.
    case notModifiedInDays(Int)

    func matches(_ item: SelectedItem, now: Date = Date()) -> Bool {
        switch self {
        case .all:
            return true
        case .category(let category):
            return item.kind == .file && item.category == category
        case .fileExtension(let ext):
            return item.kind == .file && item.fileExtension == ext
        case .atLeast(let bytes):
            return item.isSizeKnown && item.allocatedSize >= bytes
        case .notModifiedInDays(let days):
            guard item.kind == .file, let date = item.identity.modificationDate else { return false }
            return date < now.addingTimeInterval(-Double(days) * 86_400)
        }
    }

    /// The most common file extensions among `items`, for building menus.
    static func commonExtensions(in items: [SelectedItem], limit: Int = 12) -> [(ext: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in items where item.kind == .file && !item.fileExtension.isEmpty {
            counts[item.fileExtension, default: 0] += 1
        }
        return counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map { ($0.key, $0.value) }
    }
}

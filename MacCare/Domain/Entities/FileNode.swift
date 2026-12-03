import Foundation

/// An immutable node in a scanned file tree.
///
/// The scanner builds the tree bottom-up and then shares it read-only, which keeps it `Sendable`
/// without locking. Nodes store only their own name (not a full path) to keep memory usage
/// manageable for trees with millions of entries; absolute paths are reconstructed from the scan
/// root plus the chain of ancestor names.
final class FileNode: Identifiable, Sendable {
    enum Kind: UInt8, Sendable, Codable {
        case file
        case directory
        /// A directory that macOS presents as a single item (for example `.app` bundles).
        case package
        /// A symbolic link. Links are never followed during a scan.
        case symlink

        var isContainer: Bool { self == .directory || self == .package }
    }

    struct Flags: OptionSet, Sendable, Hashable {
        let rawValue: UInt8

        static let hidden = Flags(rawValue: 1 << 0)
        /// Another hard link to the same file was already counted, so this entry contributes no allocated size.
        static let hardLinkDuplicate = Flags(rawValue: 1 << 1)
        /// The folder's contents couldn't be listed (usually a permission problem).
        static let unreadable = Flags(rawValue: 1 << 2)
        /// A mount point for a different volume. Its contents weren't scanned.
        static let otherVolume = Flags(rawValue: 1 << 3)
        /// Scanning stopped because the folder was nested too deeply.
        static let depthLimited = Flags(rawValue: 1 << 4)
        /// Stored only in iCloud or another cloud service, not on this Mac, so it takes no space
        /// here. Its contents weren't listed, since listing it would download it.
        static let cloudOnly = Flags(rawValue: 1 << 5)
    }

    let name: String
    let kind: Kind
    let category: FileCategory
    let flags: Flags
    /// Sum of logical (apparent) sizes, as shown by Finder's "Size".
    let logicalSize: Int64
    /// Estimated space allocated on disk. Hard-link duplicates contribute zero. This is an estimate:
    /// APFS clones and snapshots share blocks, so freeing an item may recover less than this.
    let allocatedSize: Int64
    let modificationDate: Date?
    /// Number of non-directory items in this subtree (including this node if it is not a container).
    let fileCount: Int
    /// Number of directories in this subtree, excluding this node itself.
    let directoryCount: Int
    /// Children, sorted largest first by allocated size.
    let children: [FileNode]

    init(
        name: String,
        kind: Kind,
        category: FileCategory,
        flags: Flags,
        logicalSize: Int64,
        allocatedSize: Int64,
        modificationDate: Date?,
        fileCount: Int,
        directoryCount: Int,
        children: [FileNode]
    ) {
        self.name = name
        self.kind = kind
        self.category = category
        self.flags = flags
        self.logicalSize = logicalSize
        self.allocatedSize = allocatedSize
        self.modificationDate = modificationDate
        self.fileCount = fileCount
        self.directoryCount = directoryCount
        self.children = children
    }

    var id: ObjectIdentifier { ObjectIdentifier(self) }

    var isContainer: Bool { kind == .directory || kind == .package }

    /// Non-optional date for sorting; items without a date sort as oldest.
    var sortDate: Date { modificationDate ?? .distantPast }

    /// Creates a leaf node (file or symlink).
    static func leaf(
        name: String,
        kind: Kind,
        category: FileCategory,
        flags: Flags,
        logicalSize: Int64,
        allocatedSize: Int64,
        modificationDate: Date?
    ) -> FileNode {
        FileNode(
            name: name, kind: kind, category: category, flags: flags,
            logicalSize: logicalSize, allocatedSize: allocatedSize,
            modificationDate: modificationDate, fileCount: 1, directoryCount: 0, children: []
        )
    }

    /// Creates a container node whose totals are aggregated from `children`.
    /// `children` are expected to already be sorted.
    static func container(
        name: String,
        kind: Kind,
        category: FileCategory,
        flags: Flags,
        modificationDate: Date?,
        children: [FileNode]
    ) -> FileNode {
        var logical: Int64 = 0
        var allocated: Int64 = 0
        var files = 0
        var directories = 0
        for child in children {
            logical += child.logicalSize
            allocated += child.allocatedSize
            files += child.fileCount
            directories += child.directoryCount + (child.isContainer ? 1 : 0)
        }
        return FileNode(
            name: name, kind: kind, category: category, flags: flags,
            logicalSize: logical, allocatedSize: allocated, modificationDate: modificationDate,
            fileCount: files, directoryCount: directories, children: children
        )
    }

    /// Ordering used for children: largest allocated size first, then name.
    static func largestFirst(_ lhs: FileNode, _ rhs: FileNode) -> Bool {
        if lhs.allocatedSize != rhs.allocatedSize { return lhs.allocatedSize > rhs.allocatedSize }
        return lhs.name < rhs.name
    }
}

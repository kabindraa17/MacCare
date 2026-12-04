import Foundation

/// Lists the Trash and deletes items from it for good. This is the only place MacCare deletes
/// anything permanently, and only after you confirm.
protocol TrashManaging: Sendable {
    /// The items directly inside the Trash folder.
    func contents() async -> TrashContents
    /// The items at these paths, for when macOS won't list the Trash but still lets MacCare read
    /// items it knows the path of. Paths not directly inside the Trash folder, or no longer there,
    /// are left out.
    func items(atPaths paths: [String]) async -> [TrashItem]
    /// The allocated size of a folder or package in the Trash.
    func size(of item: TrashItem) async -> Int64?
    /// Deletes items for good. Each is deleted only if it's directly inside the Trash folder and
    /// is still the same item that was listed.
    func delete(_ items: [TrashItem]) async -> [PermanentDeletionResult]
}

/// Reads and deletes in one Trash folder with `FileManager`.
actor TrashFolderService: TrashManaging {
    private let trashFolder: URL
    private let sizer: any FolderSizing

    init(trashFolder: URL, sizer: any FolderSizing = FolderSizeCalculator()) {
        self.trashFolder = trashFolder.standardizedFileURL
        self.sizer = sizer
    }

    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileIdentifierKey,
        .addedToDirectoryDateKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
    ]

    func contents() -> TrashContents {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: trashFolder, includingPropertiesForKeys: Self.keys)
        } catch {
            switch ScanIssue.Kind.classify(error) {
            case .permissionDenied: return .noAccess
            // A Trash that was never used may not exist yet.
            case .vanished: return .items([])
            default: return .failed(error.localizedDescription)
            }
        }
        return .items(Self.sorted(entries.filter { $0.lastPathComponent != ".DS_Store" }.compactMap(item(at:))))
    }

    func items(atPaths paths: [String]) -> [TrashItem] {
        let urls = Set(paths).map { URL(filePath: $0).standardizedFileURL }
        return Self.sorted(urls.filter(isDirectlyInTrash).compactMap(item(at:)))
    }

    private func item(at url: URL) -> TrashItem? {
        guard let values = try? url.resourceValues(forKeys: Set(Self.keys)) else { return nil }
        let kind = Self.kind(values)
        return TrashItem(
            url: url,
            kind: kind,
            fileIdentifier: values.fileIdentifier,
            trashedDate: values.addedToDirectoryDate,
            allocatedSize: kind.isContainer ? nil : Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        )
    }

    private func isDirectlyInTrash(_ url: URL) -> Bool {
        url.deletingLastPathComponent().path == trashFolder.path && url.lastPathComponent != ".."
    }

    private static func sorted(_ items: [TrashItem]) -> [TrashItem] {
        items.sorted { ($0.trashedDate ?? .distantPast) > ($1.trashedDate ?? .distantPast) }
    }

    func size(of item: TrashItem) async -> Int64? {
        guard item.kind.isContainer else { return item.allocatedSize }
        return try? await sizer.size(of: item.url).allocatedSize
    }

    func delete(_ items: [TrashItem]) -> [PermanentDeletionResult] {
        items.map { PermanentDeletionResult(item: $0, outcome: delete($0)) }
    }

    private func delete(_ item: TrashItem) -> PermanentDeletionResult.Outcome {
        // Only items directly inside this Trash folder, never the folder itself or anything else.
        let url = item.url.standardizedFileURL
        guard isDirectlyInTrash(url) else {
            return .failed("It isn't in the Trash, so MacCare didn't delete it.")
        }
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: Set(Self.keys))
        } catch {
            if ScanIssue.Kind.classify(error) == .vanished { return .failed("It's no longer in the Trash.") }
            return .failed("MacCare can't reach the Trash. Turn on Full Disk Access for MacCare.")
        }
        // Still the same item that was listed: something else may have taken its name since.
        if Self.kind(values) != item.kind || (item.fileIdentifier != nil && values.fileIdentifier != item.fileIdentifier) {
            return .failed("A different item now has this name in the Trash, so MacCare left it there.")
        }
        do {
            try FileManager.default.removeItem(at: url)
            return .deleted
        } catch {
            if ScanIssue.Kind.classify(error) == .permissionDenied {
                return .failed("macOS didn't allow MacCare to delete it. Empty the Trash in Finder instead.")
            }
            return .failed(error.localizedDescription)
        }
    }

    private static func kind(_ values: URLResourceValues) -> FileNode.Kind {
        if values.isSymbolicLink == true { return .symlink }
        if values.isDirectory == true { return values.isPackage == true ? .package : .directory }
        return .file
    }
}

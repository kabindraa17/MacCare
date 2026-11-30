import Foundation
import UniformTypeIdentifiers

/// Lists directories for the File Browser using prefetched resource metadata.
actor FileSystemBrowser: DirectoryListing {
    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .isPackageKey,
        .isHiddenKey,
        .fileSizeKey,
        .totalFileSizeKey,
        .fileAllocatedSizeKey,
        .totalFileAllocatedSizeKey,
        .contentModificationDateKey,
        .creationDateKey,
        .contentTypeKey,
        .localizedTypeDescriptionKey,
        .fileIdentifierKey,
    ]
    private static let resourceKeySet = Set(resourceKeys)

    init() {}

    func list(_ directory: URL, includeHidden: Bool) throws -> DirectoryContents {
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Self.resourceKeys,
            options: includeHidden ? [] : [.skipsHiddenFiles]
        )

        var items: [FileItem] = []
        items.reserveCapacity(entries.count)
        var unreadable = 0

        for entry in entries {
            try Task.checkCancellation()
            let values: URLResourceValues
            do {
                values = try entry.resourceValues(forKeys: Self.resourceKeySet)
            } catch {
                unreadable += 1
                continue
            }
            let isHidden = values.isHidden == true
            if isHidden && !includeHidden { continue }
            items.append(Self.makeItem(url: entry, values: values))
        }
        return DirectoryContents(items: items, unreadableCount: unreadable)
    }

    static func makeItem(url: URL, values: URLResourceValues) -> FileItem {
        let kind: FileNode.Kind
        if values.isSymbolicLink == true {
            kind = .symlink
        } else if values.isDirectory == true {
            kind = values.isPackage == true ? .package : .directory
        } else {
            kind = .file
        }
        let isLeaf = !kind.isContainer
        return FileItem(
            url: url,
            name: url.lastPathComponent,
            kind: kind,
            category: kind == .directory ? .other : FileCategory.classify(values.contentType),
            typeDescription: values.localizedTypeDescription,
            logicalSize: isLeaf ? Int64(values.totalFileSize ?? values.fileSize ?? 0) : nil,
            allocatedSize: isLeaf ? Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0) : nil,
            modificationDate: values.contentModificationDate,
            creationDate: values.creationDate,
            isHidden: values.isHidden == true,
            fileIdentifier: values.fileIdentifier
        )
    }
}

/// Sums a folder's contents without building a tree. Symlinks aren't followed, and hard links
/// are counted once.
actor FolderSizeCalculator: FolderSizing {
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileSizeKey,
        .fileAllocatedSizeKey, .totalFileAllocatedSizeKey, .fileIdentifierKey, .isVolumeKey,
    ]
    private static let keySet = Set(keys)

    init() {}

    func size(of directory: URL) throws -> FolderSize {
        let errorCounter = ErrorCounter()
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Self.keys,
            options: [],
            errorHandler: { _, _ in
                errorCounter.increment()
                return true
            }
        ) else {
            throw MacCareError.locationUnreadable(path: directory.path, reason: "The folder couldn't be opened.")
        }

        var allocated: Int64 = 0
        var logical: Int64 = 0
        var files = 0
        var seen = Set<UInt64>()

        while let next = enumerator.nextObject() {
            if Task.isCancelled { throw CancellationError() }
            guard let url = next as? URL else { continue }
            guard let values = try? url.resourceValues(forKeys: Self.keySet) else {
                errorCounter.increment()
                continue
            }
            if values.isDirectory == true && values.isSymbolicLink != true {
                if values.isVolume == true { enumerator.skipDescendants() }
                continue
            }
            files += 1
            logical += Int64(values.totalFileSize ?? values.fileSize ?? 0)
            if let identifier = values.fileIdentifier, !seen.insert(identifier).inserted { continue }
            allocated += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return FolderSize(allocatedSize: allocated, logicalSize: logical, fileCount: files, unreadableCount: errorCounter.value)
    }
}

private final class ErrorCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

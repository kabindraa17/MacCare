import Foundation
import UniformTypeIdentifiers

struct FileMetadataService: FileMetadataReading {
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .isUserImmutableKey,
        .localizedTypeDescriptionKey, .contentTypeKey,
        .fileSizeKey, .totalFileSizeKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey,
        .creationDateKey, .contentModificationDateKey, .contentAccessDateKey, .addedToDirectoryDateKey,
        .fileIdentifierKey, .volumeNameKey,
    ]

    func metadata(for url: URL) throws -> FileMetadata {
        let values = try url.resourceValues(forKeys: Self.keys)
        // Attributes come from lstat, so a symlink reports the link itself.
        let attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]

        let kind: FileNode.Kind
        if values.isSymbolicLink == true {
            kind = .symlink
        } else if values.isDirectory == true {
            kind = values.isPackage == true ? .package : .directory
        } else {
            kind = .file
        }
        let isLeaf = !kind.isContainer
        let attributeNames = Self.extendedAttributeNames(of: url)

        return FileMetadata(
            url: url,
            name: url.lastPathComponent,
            kind: kind,
            typeDescription: values.localizedTypeDescription,
            contentTypeIdentifier: values.contentType?.identifier,
            logicalSize: isLeaf ? Int64(values.totalFileSize ?? values.fileSize ?? 0) : nil,
            allocatedSize: isLeaf ? Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0) : nil,
            creationDate: values.creationDate,
            modificationDate: values.contentModificationDate,
            accessDate: values.contentAccessDate,
            addedDate: values.addedToDirectoryDate,
            isHidden: values.isHidden == true,
            isLocked: values.isUserImmutable == true,
            posixPermissions: (attributes[.posixPermissions] as? NSNumber)?.intValue,
            owner: attributes[.ownerAccountName] as? String,
            group: attributes[.groupOwnerAccountName] as? String,
            hardLinkCount: (attributes[.referenceCount] as? NSNumber)?.intValue,
            fileIdentifier: values.fileIdentifier,
            volumeName: values.volumeName,
            symlinkDestination: kind == .symlink ? try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) : nil,
            extendedAttributeNames: attributeNames,
            whereFroms: attributeNames.contains(Self.whereFromsAttribute) ? Self.whereFroms(of: url) : [],
            isQuarantined: attributeNames.contains("com.apple.quarantine")
        )
    }

    private static let whereFromsAttribute = "com.apple.metadata:kMDItemWhereFroms"

    static func extendedAttributeNames(of url: URL) -> [String] {
        url.withUnsafeFileSystemRepresentation { path -> [String] in
            guard let path else { return [] }
            let length = listxattr(path, nil, 0, XATTR_NOFOLLOW)
            guard length > 0 else { return [] }
            var buffer = [CChar](repeating: 0, count: length)
            let read = listxattr(path, &buffer, length, XATTR_NOFOLLOW)
            guard read > 0 else { return [] }
            return buffer[0..<read]
                .split(separator: 0)
                .map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
                .sorted()
        }
    }

    private static func whereFroms(of url: URL) -> [String] {
        url.withUnsafeFileSystemRepresentation { path -> [String] in
            guard let path else { return [] }
            let length = getxattr(path, whereFromsAttribute, nil, 0, 0, XATTR_NOFOLLOW)
            guard length > 0 else { return [] }
            var data = Data(count: length)
            let read = data.withUnsafeMutableBytes { getxattr(path, whereFromsAttribute, $0.baseAddress, length, 0, XATTR_NOFOLLOW) }
            guard read > 0 else { return [] }
            let list = try? PropertyListSerialization.propertyList(from: data.prefix(read), format: nil)
            return (list as? [String])?.filter { !$0.isEmpty } ?? []
        }
    }
}

import Foundation

extension CloudFilesReport {
    /// Checks every file in the scan of at least `minimumSize` and keeps the downloaded ones stored
    /// in the cloud. Smaller files aren't checked: removing their downloads frees little.
    /// `progress` gets the number of files checked so far.
    @concurrent
    static func build(
        index: ScanFileIndex,
        minimumSize: Int64,
        reader: any CloudStatusReading,
        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }
    ) async throws -> CloudFilesReport {
        let candidates = index.entries.filter { $0.node.allocatedSize >= minimumSize && $0.node.kind != .symlink }
        var files: [CloudFile] = []
        for (number, entry) in candidates.enumerated() {
            if number % 100 == 0 {
                try Task.checkCancellation()
                progress(number, candidates.count)
            }
            let path = index.path(of: entry)
            guard let snapshot = reader.snapshot(of: URL(filePath: path)) else { continue }
            files.append(CloudFile(
                path: path,
                name: entry.node.name,
                folderPath: index.folderPaths[entry.folderIndex],
                allocatedSize: entry.node.allocatedSize,
                // The dates and sizes macOS reports now, so a later check can tell whether it changed.
                modificationDate: snapshot.modificationDate,
                fileSize: snapshot.fileSize,
                state: snapshot.state,
                isHidden: entry.isHidden
            ))
        }
        progress(candidates.count, candidates.count)
        files.sort { $0.allocatedSize > $1.allocatedSize }
        return CloudFilesReport(resultID: index.resultID, minimumSize: minimumSize, files: files, checkedCount: candidates.count)
    }
}

/// Removes the downloads of cloud files, after checking each one again right before.
///
/// A file's download is removed only if it's inside a folder you granted and not in a folder you
/// protected in Settings, it's still fully uploaded with nothing waiting, and it hasn't changed
/// since it was listed. macOS also refuses for anything not uploaded. Nothing is ever deleted:
/// the file stays in iCloud, and opening it downloads it again.
struct CloudDownloadEngine: Sendable {
    let reader: any CloudStatusReading
    let remover: any CloudDownloadRemoving

    @concurrent
    func removeDownloads(
        of files: [CloudFile],
        allowedRoots: [URL],
        userProtected: [String],
        progress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async -> [CloudRemovalResult] {
        let roots = allowedRoots.map(PathNormalizer.normalizedPath)
        let protected = Set(userProtected.map { PathNormalizer.normalizedPath(URL(filePath: $0)) })
        var results: [CloudRemovalResult] = []
        for (number, file) in files.enumerated() {
            if Task.isCancelled {
                results.append(CloudRemovalResult(file: file, outcome: .skipped("Stopped before MacCare got to it.")))
                continue
            }
            results.append(CloudRemovalResult(file: file, outcome: removeDownload(of: file, roots: roots, protected: protected)))
            progress(number + 1)
        }
        return results
    }

    private func removeDownload(of file: CloudFile, roots: [String], protected: Set<String>) -> CloudRemovalResult.Outcome {
        let path = PathNormalizer.normalizedPath(file.url)
        guard roots.contains(where: { PathNormalizer.isDescendant(path, of: $0) }) else {
            return .skipped("It isn't in a folder you gave MacCare access to.")
        }
        if PathNormalizer.isAtOrInside(path, anyOf: protected) {
            return .skipped("It's in a folder you protected in Settings.")
        }
        guard let now = reader.snapshot(of: file.url) else {
            return .skipped("It's no longer downloaded, or no longer in iCloud.")
        }
        guard now.state.canRemoveDownload else {
            return .skipped(now.state.explanation)
        }
        if now.modificationDate != file.modificationDate || now.fileSize != file.fileSize {
            return .skipped("It changed since MacCare checked it. Check again to see it as it is now.")
        }
        do {
            try remover.removeDownload(of: file.url)
            return .removed
        } catch {
            return Self.isPermissionError(error) ? .notAllowed : .failed(error.localizedDescription)
        }
    }

    /// Errors that mean the App Sandbox or macOS didn't let MacCare do it, rather than a problem
    /// with the file.
    static func isPermissionError(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(error.code) {
            return true
        }
        if error.domain == NSPOSIXErrorDomain, [Int(EPERM), Int(EACCES)].contains(error.code) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }
}

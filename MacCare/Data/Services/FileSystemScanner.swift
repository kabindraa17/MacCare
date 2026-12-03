import Foundation
import UniformTypeIdentifiers

/// Recursively measures a directory tree using resource metadata only. File contents are never read.
///
/// Behavior:
/// - Symbolic links are recorded but never followed, so link cycles can't cause infinite scans.
/// - Hard links are detected by file identifier; only the first link contributes allocated size.
/// - Mount points for other volumes are not descended into.
/// - Unreadable folders and files are recorded as `ScanIssue`s and the scan continues.
/// - Folders stored only in iCloud or another cloud service ("dataless") are never opened: listing
///   one makes macOS download it first, which can take minutes or hang. They take no space on this
///   Mac, so they're recorded as cloud-only with no size.
/// - File categories come from file name extensions. Asking for each file's content type costs a
///   lookup per file, about a third of the time on a warm disk.
/// - Cancellation is checked for every directory entry.
actor FileSystemScanner: FileSystemScanning {
    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .isPackageKey,
        .isHiddenKey,
        .isVolumeKey,
        .fileSizeKey,
        .totalFileSizeKey,
        .fileAllocatedSizeKey,
        .totalFileAllocatedSizeKey,
        .contentModificationDateKey,
        .fileIdentifierKey,
    ]
    private static let resourceKeySet = Set(resourceKeys)

    /// Whether a folder is stored only in the cloud. Replaced in tests, since only macOS can mark
    /// a folder that way.
    private let isCloudOnly: @Sendable (URL) -> Bool

    init(isCloudOnly: @escaping @Sendable (URL) -> Bool = FileSystemScanner.isDataless) {
        self.isCloudOnly = isCloudOnly
    }

    /// `SF_DATALESS`: the item's contents are in the cloud, and reading them downloads them.
    private static let datalessFlag: UInt32 = 0x4000_0000

    /// Checks the cloud-only flag without opening or downloading anything.
    static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            path.map { lstat($0, &info) } ?? -1
        }
        return result == 0 && info.st_flags & datalessFlag != 0
    }

    func scan(
        root: URL,
        options: ScanOptions,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> ScanResult {
        let clock = ContinuousClock()
        let startInstant = clock.now
        let startedAt = Date()
        let rootURL = Self.normalized(root)

        let rootValues: URLResourceValues
        do {
            rootValues = try rootURL.resourceValues(forKeys: Self.resourceKeySet)
        } catch {
            throw MacCareError.locationUnreadable(path: rootURL.path, reason: error.localizedDescription)
        }
        guard rootValues.isDirectory == true else {
            throw MacCareError.notADirectory(path: rootURL.path)
        }

        let context = ScanContext(
            options: options,
            excludedPaths: Set(options.excludedPaths.map { Self.normalized(URL(filePath: $0)).path }),
            clock: clock,
            start: startInstant,
            progress: progress
        )
        let rootName = rootURL.path == "/" ? "/" : rootURL.lastPathComponent
        let rootNode = try scanContainer(
            at: rootURL, name: rootName, values: rootValues, depth: 0, inheritedCategory: nil, context: context
        )
        context.emitProgress(currentPath: rootURL.path)

        return ScanResult(
            rootURL: rootURL,
            root: rootNode,
            startedAt: startedAt,
            duration: clock.now - startInstant,
            issues: context.issues,
            totalIssueCount: context.totalIssueCount,
            statistics: context.statistics,
            options: options
        )
    }

    // MARK: - Traversal

    private func scanContainer(
        at url: URL,
        name: String,
        values: URLResourceValues,
        depth: Int,
        inheritedCategory: FileCategory?,
        context: ScanContext
    ) throws -> FileNode {
        try Task.checkCancellation()

        let kind: FileNode.Kind = values.isPackage == true ? .package : .directory
        var flags: FileNode.Flags = values.isHidden == true ? [.hidden] : []
        // A package such as an .app gives all of its contents its category.
        let ownCategory = kind == .package ? context.category(of: url) : .other
        let category = inheritedCategory ?? ownCategory
        let categoryForChildren = inheritedCategory ?? (ownCategory == .other ? nil : ownCategory)

        guard depth < context.options.maxDepth else {
            flags.insert(.depthLimited)
            context.record(ScanIssue(
                path: url.path,
                kind: .depthLimitReached,
                message: "Folders are nested more than \(context.options.maxDepth) levels deep. Contents weren't scanned."
            ))
            return .container(
                name: name, kind: kind, category: category, flags: flags,
                modificationDate: values.contentModificationDate, children: []
            )
        }

        // Listing a folder that's only in the cloud downloads it first, which can take minutes or
        // never finish. It takes no space here, so record it without opening it.
        if isCloudOnly(url) {
            flags.insert(.cloudOnly)
            context.statistics.cloudOnlyFolderCount += 1
            return .container(
                name: name, kind: kind, category: category, flags: flags,
                modificationDate: values.contentModificationDate, children: []
            )
        }

        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: Self.resourceKeys,
                options: context.options.includeHiddenFiles ? [] : [.skipsHiddenFiles]
            )
        } catch {
            flags.insert(.unreadable)
            context.record(ScanIssue(path: url.path, error: error))
            return .container(
                name: name, kind: kind, category: category, flags: flags,
                modificationDate: values.contentModificationDate, children: []
            )
        }

        var children: [FileNode] = []
        children.reserveCapacity(entries.count)

        for entry in entries {
            if Task.isCancelled { throw CancellationError() }
            context.tick(entry)

            if context.isExcluded(entry) {
                context.statistics.excludedItemCount += 1
                continue
            }

            let entryValues: URLResourceValues
            do {
                entryValues = try entry.resourceValues(forKeys: Self.resourceKeySet)
            } catch {
                context.record(ScanIssue(path: entry.path, error: error))
                continue
            }

            let isHidden = entryValues.isHidden == true
            if isHidden {
                // `.skipsHiddenFiles` covers dot-files; this also covers items with the hidden flag set.
                guard context.options.includeHiddenFiles else { continue }
                context.statistics.hiddenItemCount += 1
            }

            let entryName = entry.lastPathComponent

            if entryValues.isSymbolicLink == true {
                children.append(makeLeaf(name: entryName, kind: .symlink, values: entryValues, category: .other, context: context))
                context.statistics.symlinkCount += 1
                continue
            }

            if entryValues.isDirectory == true {
                if entryValues.isVolume == true {
                    context.statistics.skippedVolumeCount += 1
                    children.append(.container(
                        name: entryName, kind: .directory, category: .other,
                        flags: isHidden ? [.otherVolume, .hidden] : [.otherVolume],
                        modificationDate: entryValues.contentModificationDate, children: []
                    ))
                    continue
                }
                context.statistics.directoryCount += 1
                children.append(try scanContainer(
                    at: entry, name: entryName, values: entryValues, depth: depth + 1,
                    inheritedCategory: categoryForChildren, context: context
                ))
                continue
            }

            let fileCategory = categoryForChildren ?? context.category(of: entry)
            children.append(makeLeaf(name: entryName, kind: .file, values: entryValues, category: fileCategory, context: context))
        }

        children.sort(by: FileNode.largestFirst)
        return .container(
            name: name, kind: kind, category: category, flags: flags,
            modificationDate: values.contentModificationDate, children: children
        )
    }

    private func makeLeaf(
        name: String,
        kind: FileNode.Kind,
        values: URLResourceValues,
        category: FileCategory,
        context: ScanContext
    ) -> FileNode {
        let logical = Int64(values.totalFileSize ?? values.fileSize ?? 0)
        var allocated = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        var flags: FileNode.Flags = values.isHidden == true ? [.hidden] : []

        if kind == .file, let identifier = values.fileIdentifier,
           !context.seenFileIdentifiers.insert(identifier).inserted {
            flags.insert(.hardLinkDuplicate)
            allocated = 0
            context.statistics.hardLinkDuplicateCount += 1
        }

        context.statistics.fileCount += 1
        context.statistics.categoryAllocatedBytes[category, default: 0] += allocated
        context.allocatedBytesSeen += allocated
        if kind == .file, allocated >= context.options.largeFileThreshold {
            context.statistics.largeFileCount += 1
            context.statistics.largeFileBytes += allocated
        }

        return .leaf(
            name: name, kind: kind, category: category, flags: flags,
            logicalSize: logical, allocatedSize: allocated, modificationDate: values.contentModificationDate
        )
    }

    /// Normalizes a URL so the root, its children, and excluded paths all use the same spelling
    /// (for example `/private/var` rather than `/var`).
    private static func normalized(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }
}

/// Mutable state for a single scan. Confined to the scanner actor and never shared.
private final class ScanContext {
    let options: ScanOptions
    let excludedPaths: Set<String>
    let clock: ContinuousClock
    let start: ContinuousClock.Instant
    let progress: @Sendable (ScanProgress) -> Void

    var statistics = ScanStatistics()
    var issues: [ScanIssue] = []
    var totalIssueCount = 0
    var seenFileIdentifiers = Set<UInt64>()
    var allocatedBytesSeen: Int64 = 0
    /// Categories by lowercased file name extension, worked out once per extension.
    private var categoriesByExtension: [String: FileCategory] = [:]

    /// The category for an item, from its file name extension.
    func category(of url: URL) -> FileCategory {
        let pathExtension = url.pathExtension.lowercased()
        guard !pathExtension.isEmpty else { return .other }
        if let known = categoriesByExtension[pathExtension] { return known }
        let category = FileCategory.classify(UTType(filenameExtension: pathExtension))
        categoriesByExtension[pathExtension] = category
        return category
    }

    private var lastEmit: ContinuousClock.Instant?
    private var entriesSinceClockCheck = 0
    private static let emitInterval: Duration = .milliseconds(100)
    private static let entriesPerClockCheck = 128

    init(
        options: ScanOptions,
        excludedPaths: Set<String>,
        clock: ContinuousClock,
        start: ContinuousClock.Instant,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) {
        self.options = options
        self.excludedPaths = excludedPaths
        self.clock = clock
        self.start = start
        self.progress = progress
    }

    func isExcluded(_ url: URL) -> Bool {
        !excludedPaths.isEmpty && excludedPaths.contains(url.path)
    }

    func record(_ issue: ScanIssue) {
        totalIssueCount += 1
        if issues.count < options.maxRecordedIssues {
            issues.append(issue)
        }
    }

    /// Called for each entry. Reports progress at most every `emitInterval`.
    /// The first entry always reports, so the UI updates immediately.
    func tick(_ url: URL) {
        entriesSinceClockCheck += 1
        guard lastEmit == nil || entriesSinceClockCheck >= Self.entriesPerClockCheck else { return }
        entriesSinceClockCheck = 0
        let now = clock.now
        if let lastEmit, now - lastEmit < Self.emitInterval { return }
        emitProgress(currentPath: url.path, at: now)
    }

    func emitProgress(currentPath: String, at instant: ContinuousClock.Instant? = nil) {
        let now = instant ?? clock.now
        lastEmit = now
        progress(ScanProgress(
            filesVisited: statistics.fileCount,
            directoriesVisited: statistics.directoryCount,
            allocatedBytes: allocatedBytesSeen,
            issueCount: totalIssueCount,
            currentPath: currentPath,
            elapsed: now - start
        ))
    }
}

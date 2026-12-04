import Foundation
import os
import UniformTypeIdentifiers

/// Recursively measures a directory tree using resource metadata only. File contents are never read.
///
/// Behavior:
/// - Several workers list separate folders at once: up to 8 on an SSD, 2 on a hard disk or network
///   volume (`ScanParallelism`). A worker that finishes takes the next folder any other worker
///   reaches, so one large folder doesn't leave the rest idle. The result is the same however many
///   workers ran and whichever finished first.
/// - Symbolic links are recorded but never followed, so link cycles can't cause infinite scans.
/// - Hard links are detected by file identifier. Only one link contributes allocated size: the
///   one whose path sorts first, so it's the same link in every scan.
/// - Mount points for other volumes are not descended into.
/// - Unreadable folders and files are recorded as `ScanIssue`s and the scan continues.
/// - Folders stored only in iCloud or another cloud service ("dataless") are never opened: listing
///   one makes macOS download it first, which can take minutes or hang. They take no space on this
///   Mac, so they're recorded as cloud-only with no size.
/// - File categories come from file name extensions. Asking for each file's content type costs a
///   lookup per file, about a third of the time on a warm disk.
/// - Recorded issues are the first `ScanOptions.maxRecordedIssues` by path.
/// - Cancellation is checked for every directory entry, in every worker.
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
        .linkCountKey,
    ]
    static let resourceKeySet = Set(resourceKeys)

    /// Whether a folder is stored only in the cloud. Replaced in tests, since only macOS can mark
    /// a folder that way.
    private let isCloudOnly: @Sendable (URL) -> Bool
    /// How many folders to list at once when scanning a folder. Replaced in tests to compare
    /// parallel scans with one-at-a-time ones.
    private let workers: @Sendable (URL) -> Int

    init(
        isCloudOnly: @escaping @Sendable (URL) -> Bool = FileSystemScanner.isDataless,
        workers: @escaping @Sendable (URL) -> Int = ScanParallelism.workers(for:)
    ) {
        self.isCloudOnly = isCloudOnly
        self.workers = workers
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

        let shared = ScanShared(
            options: options,
            excludedPaths: Set(options.excludedPaths.map { Self.normalized(URL(filePath: $0)).path }),
            isCloudOnly: isCloudOnly,
            slots: WorkerSlots(count: max(1, workers(rootURL))),
            meter: ProgressMeter(clock: clock, start: startInstant, progress: progress)
        )
        let rootName = rootURL.path == "/" ? "/" : rootURL.lastPathComponent
        let folder = ScanFolder(url: rootURL, name: rootName, values: rootValues)
        var (rootNode, tally) = try await ScanWalker(shared: shared).scanTree(folder)

        var statistics = tally.statistics
        let demoted = shared.hardLinks.withLock { $0.demotedPaths }
        if !demoted.isEmpty {
            rootNode = Self.markingHardLinkDuplicates(
                PathTrie(paths: demoted, under: rootURL.path), in: rootNode,
                statistics: &statistics, threshold: options.largeFileThreshold
            )
        }
        tally.issues.sort(by: ScanIssue.byPath)
        shared.meter.finish(statistics: statistics, issueCount: tally.totalIssueCount, currentPath: rootURL.path)

        return ScanResult(
            rootURL: rootURL,
            root: rootNode,
            startedAt: startedAt,
            duration: clock.now - startInstant,
            issues: Array(tally.issues.prefix(options.maxRecordedIssues)),
            totalIssueCount: tally.totalIssueCount,
            statistics: statistics,
            options: options
        )
    }

    /// Normalizes a URL so the root, its children, and excluded paths all use the same spelling
    /// (for example `/private/var` rather than `/var`).
    private static func normalized(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Marks hard links that were counted before a link whose path sorts first turned up in
    /// another worker, and takes their size out of the totals.
    private static func markingHardLinkDuplicates(
        _ trie: PathTrie, in node: FileNode, statistics: inout ScanStatistics, threshold: Int64
    ) -> FileNode {
        var children: [FileNode] = []
        children.reserveCapacity(node.children.count)
        for child in node.children {
            guard let subtrie = trie.children[child.name] else {
                children.append(child)
                continue
            }
            if child.isContainer {
                children.append(markingHardLinkDuplicates(subtrie, in: child, statistics: &statistics, threshold: threshold))
            } else if subtrie.isTerminal, child.kind == .file, !child.flags.contains(.hardLinkDuplicate) {
                statistics.hardLinkDuplicateCount += 1
                statistics.categoryAllocatedBytes[child.category, default: 0] -= child.allocatedSize
                if child.allocatedSize >= threshold {
                    statistics.largeFileCount -= 1
                    statistics.largeFileBytes -= child.allocatedSize
                }
                children.append(.leaf(
                    name: child.name, kind: child.kind, category: child.category,
                    flags: child.flags.union(.hardLinkDuplicate), logicalSize: child.logicalSize,
                    allocatedSize: 0, modificationDate: child.modificationDate
                ))
            } else {
                children.append(child)
            }
        }
        children.sort(by: FileNode.largestFirst)
        return .container(
            name: node.name, kind: node.kind, category: node.category, flags: node.flags,
            modificationDate: node.modificationDate, children: children
        )
    }
}

// MARK: - Walking the tree

/// A folder to scan, with the details read when its parent was listed.
private struct ScanFolder: Sendable {
    let url: URL
    let name: String
    let isPackage: Bool
    let isHidden: Bool
    let modificationDate: Date?

    init(url: URL, name: String, values: URLResourceValues) {
        self.url = url
        self.name = name
        isPackage = values.isPackage == true
        isHidden = values.isHidden == true
        modificationDate = values.contentModificationDate
    }
}

/// Scans folders, handing some to other workers when a worker is free.
private struct ScanWalker: Sendable {
    let shared: ScanShared

    /// Scans a whole tree, starting in this task.
    @concurrent
    func scanTree(_ folder: ScanFolder) async throws -> (FileNode, ScanTally) {
        var tally = ScanTally()
        defer { tally.releaseSlot(to: shared.slots) }
        let node = try await scanContainer(folder, depth: 0, inheritedCategory: nil, tally: &tally)
        tally.flushProgress(to: shared.meter, currentPath: folder.url.path)
        return (node, tally)
    }

    private func scanContainer(
        _ folder: ScanFolder,
        depth: Int,
        inheritedCategory: FileCategory?,
        tally: inout ScanTally
    ) async throws -> FileNode {
        // Listing a folder is the work workers share, so a task that gave up its worker while
        // waiting for others takes one back first.
        await tally.acquireSlot(from: shared.slots)
        try Task.checkCancellation()

        let options = shared.options
        let kind: FileNode.Kind = folder.isPackage ? .package : .directory
        var flags: FileNode.Flags = folder.isHidden ? [.hidden] : []
        // A package such as an .app gives all of its contents its category.
        let ownCategory = kind == .package ? tally.category(of: folder.url) : .other
        let category = inheritedCategory ?? ownCategory
        let categoryForChildren = inheritedCategory ?? (ownCategory == .other ? nil : ownCategory)

        func container(_ flags: FileNode.Flags, _ children: [FileNode] = []) -> FileNode {
            .container(
                name: folder.name, kind: kind, category: category, flags: flags,
                modificationDate: folder.modificationDate, children: children
            )
        }

        guard depth < options.maxDepth else {
            flags.insert(.depthLimited)
            tally.record(ScanIssue(
                path: folder.url.path,
                kind: .depthLimitReached,
                message: "Folders are nested more than \(options.maxDepth) levels deep. Contents weren't scanned."
            ), cap: options.maxRecordedIssues)
            return container(flags)
        }

        // Listing a folder that's only in the cloud downloads it first, which can take minutes or
        // never finish. It takes no space here, so record it without opening it.
        if shared.isCloudOnly(folder.url) {
            flags.insert(.cloudOnly)
            tally.statistics.cloudOnlyFolderCount += 1
            return container(flags)
        }

        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: folder.url,
                includingPropertiesForKeys: FileSystemScanner.resourceKeys,
                options: options.includeHiddenFiles ? [] : [.skipsHiddenFiles]
            )
        } catch {
            flags.insert(.unreadable)
            tally.record(ScanIssue(path: folder.url.path, error: error), cap: options.maxRecordedIssues)
            return container(flags)
        }

        var children: [FileNode] = []
        children.reserveCapacity(entries.count)
        var subfolders: [ScanFolder] = []

        for entry in entries {
            if Task.isCancelled { throw CancellationError() }
            tally.tick(entry, meter: shared.meter)

            if shared.isExcluded(entry) {
                tally.statistics.excludedItemCount += 1
                continue
            }

            let entryValues: URLResourceValues
            do {
                entryValues = try entry.resourceValues(forKeys: FileSystemScanner.resourceKeySet)
            } catch {
                tally.record(ScanIssue(path: entry.path, error: error), cap: options.maxRecordedIssues)
                continue
            }

            let isHidden = entryValues.isHidden == true
            if isHidden {
                // `.skipsHiddenFiles` covers dot-files; this also covers items with the hidden flag set.
                guard options.includeHiddenFiles else { continue }
                tally.statistics.hiddenItemCount += 1
            }

            let entryName = entry.lastPathComponent

            if entryValues.isSymbolicLink == true {
                children.append(makeLeaf(entry, name: entryName, kind: .symlink, values: entryValues, category: .other, tally: &tally))
                tally.statistics.symlinkCount += 1
                continue
            }

            if entryValues.isDirectory == true {
                if entryValues.isVolume == true {
                    tally.statistics.skippedVolumeCount += 1
                    children.append(.container(
                        name: entryName, kind: .directory, category: .other,
                        flags: isHidden ? [.otherVolume, .hidden] : [.otherVolume],
                        modificationDate: entryValues.contentModificationDate, children: []
                    ))
                    continue
                }
                tally.countDirectory()
                subfolders.append(ScanFolder(url: entry, name: entryName, values: entryValues))
                continue
            }

            let fileCategory = categoryForChildren ?? tally.category(of: entry)
            children.append(makeLeaf(entry, name: entryName, kind: .file, values: entryValues, category: fileCategory, tally: &tally))
        }

        if !subfolders.isEmpty {
            try await scanSubfolders(
                subfolders, depth: depth + 1, inheritedCategory: categoryForChildren,
                into: &children, tally: &tally
            )
        }

        children.sort(by: FileNode.largestFirst)
        return container(flags, children)
    }

    /// Scans subfolders here, one after another, until a worker is free. From then on each
    /// subfolder goes to a free worker, and the rest are scanned here. The last is always scanned
    /// here, since this task would otherwise only wait.
    private func scanSubfolders(
        _ folders: [ScanFolder],
        depth: Int,
        inheritedCategory: FileCategory?,
        into children: inout [FileNode],
        tally: inout ScanTally
    ) async throws {
        var next = 0
        while next < folders.count {
            if next < folders.count - 1, shared.slots.tryAcquire() { break }
            children.append(try await scanContainer(folders[next], depth: depth, inheritedCategory: inheritedCategory, tally: &tally))
            next += 1
        }
        guard next < folders.count else { return }

        // A worker is held for `folders[next]`.
        try await withThrowingTaskGroup(of: (FileNode, ScanTally).self) { group in
            var heldWorker = true
            for index in next..<folders.count {
                let folder = folders[index]
                if index < folders.count - 1, heldWorker || shared.slots.tryAcquire() {
                    heldWorker = false
                    let walker = self
                    let categories = tally.categoryCache
                    group.addTask {
                        var childTally = ScanTally(categoryCache: categories, holdsSlot: true)
                        defer { childTally.releaseSlot(to: walker.shared.slots) }
                        let node = try await walker.scanContainer(
                            folder, depth: depth, inheritedCategory: inheritedCategory, tally: &childTally
                        )
                        childTally.flushProgress(to: walker.shared.meter, currentPath: folder.url.path)
                        return (node, childTally)
                    }
                } else {
                    children.append(try await scanContainer(folder, depth: depth, inheritedCategory: inheritedCategory, tally: &tally))
                }
            }
            // Waiting lists nothing, so another task can use this worker meanwhile.
            tally.releaseSlot(to: shared.slots)
            for try await (node, childTally) in group {
                children.append(node)
                tally.merge(childTally, cap: shared.options.maxRecordedIssues)
            }
        }
    }

    private func makeLeaf(
        _ url: URL,
        name: String,
        kind: FileNode.Kind,
        values: URLResourceValues,
        category: FileCategory,
        tally: inout ScanTally
    ) -> FileNode {
        let logical = Int64(values.totalFileSize ?? values.fileSize ?? 0)
        var allocated = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        var flags: FileNode.Flags = values.isHidden == true ? [.hidden] : []

        if kind == .file, (values.linkCount ?? 1) > 1, let identifier = values.fileIdentifier,
           !shared.claimHardLink(identifier, path: url.path) {
            flags.insert(.hardLinkDuplicate)
            allocated = 0
            tally.statistics.hardLinkDuplicateCount += 1
        }

        tally.countFile(allocated: allocated, category: category)
        if kind == .file, allocated >= shared.options.largeFileThreshold {
            tally.statistics.largeFileCount += 1
            tally.statistics.largeFileBytes += allocated
        }

        return .leaf(
            name: name, kind: kind, category: category, flags: flags,
            logicalSize: logical, allocatedSize: allocated, modificationDate: values.contentModificationDate
        )
    }
}

// MARK: - Shared state

/// State all workers of one scan share. Everything that changes is behind a lock.
private final class ScanShared: Sendable {
    let options: ScanOptions
    let excludedPaths: Set<String>
    let isCloudOnly: @Sendable (URL) -> Bool
    let slots: WorkerSlots
    let meter: ProgressMeter
    let hardLinks = OSAllocatedUnfairLock(initialState: HardLinks())

    init(
        options: ScanOptions,
        excludedPaths: Set<String>,
        isCloudOnly: @escaping @Sendable (URL) -> Bool,
        slots: WorkerSlots,
        meter: ProgressMeter
    ) {
        self.options = options
        self.excludedPaths = excludedPaths
        self.isCloudOnly = isCloudOnly
        self.slots = slots
        self.meter = meter
    }

    func isExcluded(_ url: URL) -> Bool {
        !excludedPaths.isEmpty && excludedPaths.contains(url.path)
    }

    /// Whether this link of a hard-linked file counts its size. It does if its path sorts before
    /// every other link seen so far; a link it replaces is marked once the scan finishes.
    func claimHardLink(_ identifier: UInt64, path: String) -> Bool {
        hardLinks.withLock { state in
            guard let counted = state.countedPaths[identifier] else {
                state.countedPaths[identifier] = path
                return true
            }
            guard path < counted else { return false }
            state.countedPaths[identifier] = path
            state.demotedPaths.append(counted)
            return true
        }
    }
}

/// Hard-linked files seen so far, by file identifier.
private struct HardLinks: Sendable {
    /// The link that counts for each file.
    var countedPaths: [UInt64: String] = [:]
    /// Links that counted until a link whose path sorts first turned up.
    var demotedPaths: [String] = []
}

/// Limits how many tasks list folders at once. A task holds a worker while it lists folders and
/// gives it back while it only waits for others.
private final class WorkerSlots: Sendable {
    private struct State {
        var free: Int
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(count: Int) {
        state = OSAllocatedUnfairLock(initialState: State(free: count))
    }

    /// Takes a free worker, if there is one and no task is already waiting for it.
    func tryAcquire() -> Bool {
        state.withLock { state in
            guard state.free > 0 else { return false }
            state.free -= 1
            return true
        }
    }

    /// Takes a worker, waiting for one to be given back if none is free.
    func acquire() async {
        if tryAcquire() { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let acquired = state.withLock { state in
                if state.free > 0 {
                    state.free -= 1
                    return true
                }
                state.waiting.append(continuation)
                return false
            }
            if acquired { continuation.resume() }
        }
    }

    /// Gives a worker back, straight to the task that has waited longest.
    func release() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if state.waiting.isEmpty {
                state.free += 1
                return nil
            }
            return state.waiting.removeFirst()
        }
        waiter?.resume()
    }
}

/// Totals across all workers, reported at most every 100 ms.
private final class ProgressMeter: Sendable {
    private struct State {
        var files = 0
        var directories = 0
        var allocatedBytes: Int64 = 0
        var issues = 0
        var lastEmit: ContinuousClock.Instant?
    }

    private static let emitInterval: Duration = .milliseconds(100)

    private let clock: ContinuousClock
    private let start: ContinuousClock.Instant
    private let progress: @Sendable (ScanProgress) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(clock: ContinuousClock, start: ContinuousClock.Instant, progress: @escaping @Sendable (ScanProgress) -> Void) {
        self.clock = clock
        self.start = start
        self.progress = progress
    }

    /// Adds a worker's counts since its last report. Reports if nothing has been reported yet,
    /// so the window updates straight away, or if the last report is old enough.
    func add(files: Int, directories: Int, allocatedBytes: Int64, issues: Int, currentPath: String) {
        let now = clock.now
        // Reported inside the lock, so updates arrive in order.
        state.withLockUnchecked { state in
            state.files += files
            state.directories += directories
            state.allocatedBytes += allocatedBytes
            state.issues += issues
            if let lastEmit = state.lastEmit, now - lastEmit < Self.emitInterval { return }
            state.lastEmit = now
            progress(ScanProgress(
                filesVisited: state.files,
                directoriesVisited: state.directories,
                allocatedBytes: state.allocatedBytes,
                issueCount: state.issues,
                currentPath: currentPath,
                elapsed: now - start
            ))
        }
    }

    /// Reports the finished scan's exact totals.
    func finish(statistics: ScanStatistics, issueCount: Int, currentPath: String) {
        let now = clock.now
        state.withLockUnchecked { state in
            state.lastEmit = now
            progress(ScanProgress(
                filesVisited: statistics.fileCount,
                directoriesVisited: statistics.directoryCount,
                allocatedBytes: statistics.categoryAllocatedBytes.values.reduce(0, +),
                issueCount: issueCount,
                currentPath: currentPath,
                elapsed: now - start
            ))
        }
    }
}

// MARK: - Per-task state

/// What one task has found. Tasks keep their own and merge them when they finish, so counting
/// needs no locks.
private struct ScanTally: Sendable {
    var statistics = ScanStatistics()
    /// Up to twice the recorded-issue cap, trimmed to the cap by path when it fills up.
    var issues: [ScanIssue] = []
    var totalIssueCount = 0
    /// Categories by lowercased file name extension, worked out once per extension. A task
    /// starts with a copy of the one that started it.
    var categoryCache: [String: FileCategory] = [:]
    /// Whether this task holds a worker.
    var holdsSlot = false

    // Counts not yet added to the progress meter.
    private var unreportedFiles = 0
    private var unreportedDirectories = 0
    private var unreportedBytes: Int64 = 0
    private var unreportedIssues = 0
    private var entriesSinceReport = 0
    private var hasReported = false
    private static let entriesPerReport = 128

    init(categoryCache: [String: FileCategory] = [:], holdsSlot: Bool = false) {
        self.categoryCache = categoryCache
        self.holdsSlot = holdsSlot
    }

    /// The category for an item, from its file name extension.
    mutating func category(of url: URL) -> FileCategory {
        let pathExtension = url.pathExtension.lowercased()
        guard !pathExtension.isEmpty else { return .other }
        if let known = categoryCache[pathExtension] { return known }
        let category = FileCategory.classify(UTType(filenameExtension: pathExtension))
        categoryCache[pathExtension] = category
        return category
    }

    mutating func countFile(allocated: Int64, category: FileCategory) {
        statistics.fileCount += 1
        statistics.categoryAllocatedBytes[category, default: 0] += allocated
        unreportedFiles += 1
        unreportedBytes += allocated
    }

    mutating func countDirectory() {
        statistics.directoryCount += 1
        unreportedDirectories += 1
    }

    mutating func record(_ issue: ScanIssue, cap: Int) {
        totalIssueCount += 1
        unreportedIssues += 1
        guard cap > 0 else { return }
        issues.append(issue)
        trimIssues(cap: cap)
    }

    /// Called for each entry. Adds this task's counts to the meter every so often, and on its
    /// first entry.
    mutating func tick(_ url: URL, meter: ProgressMeter) {
        entriesSinceReport += 1
        guard !hasReported || entriesSinceReport >= Self.entriesPerReport else { return }
        flushProgress(to: meter, currentPath: url.path)
    }

    mutating func flushProgress(to meter: ProgressMeter, currentPath: String) {
        hasReported = true
        entriesSinceReport = 0
        meter.add(
            files: unreportedFiles, directories: unreportedDirectories,
            allocatedBytes: unreportedBytes, issues: unreportedIssues, currentPath: currentPath
        )
        unreportedFiles = 0
        unreportedDirectories = 0
        unreportedBytes = 0
        unreportedIssues = 0
    }

    /// Adds a finished task's findings. Its progress was already reported.
    mutating func merge(_ other: ScanTally, cap: Int) {
        statistics.add(other.statistics)
        totalIssueCount += other.totalIssueCount
        issues.append(contentsOf: other.issues)
        trimIssues(cap: cap)
    }

    mutating func acquireSlot(from slots: WorkerSlots) async {
        guard !holdsSlot else { return }
        await slots.acquire()
        holdsSlot = true
    }

    mutating func releaseSlot(to slots: WorkerSlots) {
        guard holdsSlot else { return }
        slots.release()
        holdsSlot = false
    }

    private mutating func trimIssues(cap: Int) {
        guard issues.count > cap * 2 else { return }
        issues.sort(by: ScanIssue.byPath)
        issues.removeSubrange(cap...)
    }
}

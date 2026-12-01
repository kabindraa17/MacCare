import CryptoKit
import Foundation
import os

/// Reads file contents to compute SHA-256 digests. Files are only ever opened for reading.
struct FileHasher: Sendable {
    /// Bytes read from each end of a file for its sample digest.
    let sampleLength: Int
    let chunkLength: Int

    init(sampleLength: Int = 64 * 1024, chunkLength: Int = 1024 * 1024) {
        self.sampleLength = sampleLength
        self.chunkLength = chunkLength
    }

    /// A digest of the first and last `sampleLength` bytes. Files that differ there can't be
    /// duplicates, which rules out most same-size files without reading them in full. For a file no
    /// longer than two samples this reads the whole file, so the digest is the full SHA-256 and
    /// `isComplete` is true.
    func sampleDigest(of url: URL, size: Int64) throws -> (digest: String, isComplete: Bool) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        if size <= Int64(sampleLength * 2) {
            var hasher = SHA256()
            var total: Int64 = 0
            while let data = try handle.read(upToCount: chunkLength), !data.isEmpty {
                hasher.update(data: data)
                total += Int64(data.count)
            }
            guard total == size else { throw HashingError.sizeMismatch }
            return (Self.hex(hasher.finalize()), true)
        }

        var hasher = SHA256()
        let head = try handle.read(upToCount: sampleLength) ?? Data()
        try handle.seek(toOffset: UInt64(size) - UInt64(sampleLength))
        let tail = try handle.read(upToCount: sampleLength) ?? Data()
        guard head.count == sampleLength, tail.count == sampleLength else { throw HashingError.sizeMismatch }
        hasher.update(data: head)
        hasher.update(data: tail)
        return (Self.hex(hasher.finalize()), false)
    }

    /// The SHA-256 digest of the whole file, read in chunks. Checks for cancellation between chunks
    /// and reports each chunk's length to `onBytes`.
    func fullDigest(of url: URL, expectedSize: Int64, onBytes: (Int) -> Void) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: chunkLength), !data.isEmpty else { break }
            hasher.update(data: data)
            total += Int64(data.count)
            onBytes(data.count)
        }
        guard total == expectedSize else { throw HashingError.sizeMismatch }
        return Self.hex(hasher.finalize())
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    enum HashingError: Error {
        /// The file's length didn't match its size, so it changed while being read.
        case sizeMismatch
    }
}

/// Finds identical files among same-size candidates in two passes:
/// 1. A sample digest of each file's start and end rules out most non-duplicates cheaply.
/// 2. Files whose samples match are read in full and compared by SHA-256.
///
/// Before reading, each file is checked against the scan (size and modification date). Files that
/// changed since the scan or while being read, and extra hard links to the same file, are left out.
struct DuplicateFinder: DuplicateFinding {
    var hasher = FileHasher()
    /// Files read at the same time. A few parallel reads keep SSDs busy without flooding them.
    var concurrency = 4

    @concurrent
    func findDuplicates(
        in sizeGroups: [[DuplicateCandidate]],
        progress: @escaping @Sendable (DuplicateSearchProgress) -> Void
    ) async throws -> DuplicateSearchOutcome {
        try Task.checkCancellation()
        let tracker = ProgressTracker(report: progress)
        let hasher = hasher

        // Pass 1: sample every candidate.
        let candidates = sizeGroups.flatMap { $0 }
        tracker.begin(.sampling, fileTotal: candidates.count, byteTotal: 0)
        let sampled = try await boundedMap(candidates, width: concurrency) { candidate in
            defer { tracker.finishFile(candidate.node.name) }
            return Self.sample(candidate, hasher: hasher)
        }

        var unreadable = 0
        var changed = 0
        var compared = 0
        var finalGroups: [DuplicateGroup] = []
        var needFullHash: [[SampledFile]] = []
        var bytesRead: Int64 = 0

        var offset = 0
        for sizeGroup in sizeGroups {
            let results = sampled[offset..<(offset + sizeGroup.count)]
            offset += sizeGroup.count

            var files: [SampledFile] = []
            var seenIdentifiers = Set<UInt64>()
            for result in results {
                switch result {
                case .unreadable: unreadable += 1
                case .changed: changed += 1
                case .sampled(let file):
                    // Another hard link to a file already listed is the same file, not a copy.
                    if let identifier = file.state.fileIdentifier, !seenIdentifiers.insert(identifier).inserted { continue }
                    files.append(file)
                    bytesRead += file.bytesRead
                }
            }
            compared += files.count

            for matching in Dictionary(grouping: files, by: \.sampleDigest).values where matching.count > 1 {
                if matching[0].sampleIsComplete {
                    finalGroups.append(Self.group(matching, digest: matching[0].sampleDigest))
                } else {
                    needFullHash.append(matching)
                }
            }
        }

        // Pass 2: hash whole files whose samples matched.
        let toHash = needFullHash.flatMap { $0 }
        tracker.begin(.hashing, fileTotal: toHash.count, byteTotal: toHash.reduce(0) { $0 + $1.candidate.node.logicalSize })
        let hashed = try await boundedMap(toHash, width: concurrency) { file in
            defer { tracker.finishFile(file.candidate.node.name) }
            return Self.hash(file, hasher: hasher) { tracker.addBytes($0) }
        }

        offset = 0
        for sampleGroup in needFullHash {
            let results = hashed[offset..<(offset + sampleGroup.count)]
            offset += sampleGroup.count
            var digested: [(file: SampledFile, digest: String)] = []
            for (file, result) in zip(sampleGroup, results) {
                switch result {
                case .unreadable: unreadable += 1
                case .changed: changed += 1
                case .hashed(let digest):
                    digested.append((file, digest))
                    bytesRead += file.candidate.node.logicalSize
                }
            }
            for matching in Dictionary(grouping: digested, by: \.digest).values where matching.count > 1 {
                finalGroups.append(Self.group(matching.map(\.file), digest: matching[0].digest))
            }
        }
        tracker.finish()

        return DuplicateSearchOutcome(
            groups: finalGroups, comparedCount: compared, unreadableCount: unreadable,
            changedCount: changed, bytesRead: bytesRead
        )
    }

    // MARK: - Per-file work

    struct FileState: Sendable, Equatable {
        let size: Int64
        let modificationDate: Date?
        let fileIdentifier: UInt64?
        let mayShareStorage: Bool
    }

    struct SampledFile: Sendable {
        let candidate: DuplicateCandidate
        let state: FileState
        let sampleDigest: String
        let sampleIsComplete: Bool
        let bytesRead: Int64
    }

    enum SampleResult: Sendable {
        case sampled(SampledFile)
        case changed
        case unreadable
    }

    enum HashResult: Sendable {
        case hashed(String)
        case changed
        case unreadable
    }

    private static let stateKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .fileSizeKey, .totalFileSizeKey, .contentModificationDateKey,
        .fileIdentifierKey, .mayShareFileContentKey,
    ]

    /// Reads the file's current state. A fresh URL avoids cached resource values.
    static func currentState(of path: String) throws -> FileState? {
        let values = try URL(filePath: path).resourceValues(forKeys: stateKeys)
        guard values.isRegularFile == true else { return nil }
        return FileState(
            size: Int64(values.totalFileSize ?? values.fileSize ?? 0),
            modificationDate: values.contentModificationDate,
            fileIdentifier: values.fileIdentifier,
            mayShareStorage: values.mayShareFileContent == true
        )
    }

    /// Whether the file on disk is still what the scan saw.
    static func matchesScan(_ state: FileState, _ node: FileNode) -> Bool {
        guard state.size == node.logicalSize else { return false }
        if let scanned = node.modificationDate, let current = state.modificationDate {
            return abs(current.timeIntervalSince(scanned)) <= 1
        }
        return node.modificationDate == nil && state.modificationDate == nil
    }

    static func sample(_ candidate: DuplicateCandidate, hasher: FileHasher) -> SampleResult {
        do {
            guard let state = try currentState(of: candidate.path) else { return .changed }
            guard matchesScan(state, candidate.node) else { return .changed }
            let sample = try hasher.sampleDigest(of: URL(filePath: candidate.path), size: state.size)
            let read = sample.isComplete ? state.size : Int64(hasher.sampleLength * 2)
            if sample.isComplete {
                // The whole file was read, so make sure it didn't change meanwhile.
                guard try currentState(of: candidate.path) == state else { return .changed }
            }
            return .sampled(SampledFile(
                candidate: candidate, state: state, sampleDigest: sample.digest,
                sampleIsComplete: sample.isComplete, bytesRead: read
            ))
        } catch FileHasher.HashingError.sizeMismatch {
            return .changed
        } catch {
            return ScanIssue.Kind.classify(error) == .vanished ? .changed : .unreadable
        }
    }

    static func hash(_ file: SampledFile, hasher: FileHasher, onBytes: (Int) -> Void) -> HashResult {
        let path = file.candidate.path
        do {
            let digest = try hasher.fullDigest(of: URL(filePath: path), expectedSize: file.state.size, onBytes: onBytes)
            // A file modified while it was read has an unreliable digest.
            guard try currentState(of: path) == file.state else { return .changed }
            return .hashed(digest)
        } catch FileHasher.HashingError.sizeMismatch {
            return .changed
        } catch is CancellationError {
            return .changed
        } catch {
            return ScanIssue.Kind.classify(error) == .vanished ? .changed : .unreadable
        }
    }

    static func group(_ files: [SampledFile], digest: String) -> DuplicateGroup {
        let size = files[0].candidate.node.logicalSize
        return DuplicateGroup(
            id: "\(size):\(digest)",
            logicalSize: size,
            files: files
                .map {
                    DuplicateFile(
                        path: $0.candidate.path, node: $0.candidate.node, fileIdentifier: $0.state.fileIdentifier,
                        mayShareStorage: $0.state.mayShareStorage, isHidden: $0.candidate.isHidden
                    )
                }
                .sorted { $0.path < $1.path }
        )
    }

    // MARK: - Concurrency

    /// Transforms `items` with at most `width` running at once, keeping the input order.
    /// Throws `CancellationError` if the task is cancelled.
    private func boundedMap<Input: Sendable, Output: Sendable>(
        _ items: [Input],
        width: Int,
        _ transform: @escaping @Sendable (Input) -> Output
    ) async throws -> [Output] {
        guard !items.isEmpty else { return [] }
        var results = [Output?](repeating: nil, count: items.count)
        try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            func addNext() {
                let index = next
                let item = items[index]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    return (index, transform(item))
                }
            }
            for _ in 0..<min(max(1, width), items.count) { addNext() }
            while let (index, output) = try await group.next() {
                results[index] = output
                if next < items.count { addNext() }
            }
        }
        try Task.checkCancellation()
        return results.map { $0! }
    }
}

/// Collects progress from parallel workers and reports it at most every 100 ms.
private final class ProgressTracker: Sendable {
    private struct State {
        var progress = DuplicateSearchProgress(stage: .sampling, filesDone: 0, fileTotal: 0, bytesDone: 0, byteTotal: 0, currentName: "")
        var lastReport: ContinuousClock.Instant?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let report: @Sendable (DuplicateSearchProgress) -> Void
    private static let interval: Duration = .milliseconds(100)

    init(report: @escaping @Sendable (DuplicateSearchProgress) -> Void) {
        self.report = report
    }

    func begin(_ stage: DuplicateSearchProgress.Stage, fileTotal: Int, byteTotal: Int64) {
        let progress = DuplicateSearchProgress(stage: stage, filesDone: 0, fileTotal: fileTotal, bytesDone: 0, byteTotal: byteTotal, currentName: "")
        state.withLock {
            $0.progress = progress
            $0.lastReport = ContinuousClock.now
        }
        report(progress)
    }

    func addBytes(_ count: Int) {
        update { $0.bytesDone += Int64(count) }
    }

    func finishFile(_ name: String) {
        update {
            $0.filesDone += 1
            $0.currentName = name
        }
    }

    func finish() {
        report(state.withLock { $0.progress })
    }

    private func update(_ change: @Sendable (inout DuplicateSearchProgress) -> Void) {
        let now = ContinuousClock.now
        let due: DuplicateSearchProgress? = state.withLock { state in
            change(&state.progress)
            if let last = state.lastReport, now - last < Self.interval { return nil }
            state.lastReport = now
            return state.progress
        }
        if let due { report(due) }
    }
}

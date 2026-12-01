import CryptoKit
import Foundation
import Testing
@testable import MacCare

// MARK: - Fixtures

/// Deterministic, varied bytes, so different seeds give different contents.
private func bytes(_ count: Int, seed: UInt8) -> Data {
    var data = Data(count: count)
    for index in 0..<count {
        data[index] = UInt8(truncatingIfNeeded: index &* 31 &+ Int(seed) &* 7 &+ (index >> 8))
    }
    return data
}

@discardableResult
private func write(_ data: Data, _ relativePath: String, in tmp: TemporaryDirectory) throws -> URL {
    let url = tmp.url.appending(path: relativePath)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
    return url
}

private func scan(_ root: URL) async throws -> ScanResult {
    try await FileSystemScanner().scan(root: root, options: ScanOptions(), progress: { _ in })
}

private func duplicates(
    in result: ScanResult,
    home: URL,
    _ configure: (inout DuplicateSearchCriteria) -> Void = { $0.minimumSize = 1 }
) async throws -> (DuplicateSizeGroups, DuplicateSearchOutcome) {
    var criteria = DuplicateSearchCriteria()
    configure(&criteria)
    let groups = try criteria.sizeGroups(in: ScanFileIndex.make(from: result), homeDirectory: home)
    let outcome = try await DuplicateFinder(hasher: FileHasher(sampleLength: 4_096, chunkLength: 8_192))
        .findDuplicates(in: groups.groups, progress: { _ in })
    return (groups, outcome)
}

private func names(_ group: DuplicateGroup) -> [String] {
    group.files.map { $0.path.components(separatedBy: "/").suffix(2).joined(separator: "/") }
}

// MARK: - Hashing

@Suite("File hashing")
struct FileHasherTests {
    @Test("The full digest is the file's SHA-256")
    func fullDigest() throws {
        let tmp = try TemporaryDirectory()
        let data = bytes(100_000, seed: 3)
        let file = try write(data, "a.bin", in: tmp)
        var reported = 0
        let digest = try FileHasher(chunkLength: 7_000).fullDigest(of: file, expectedSize: Int64(data.count)) { reported += $0 }
        #expect(digest == FileHasher.hex(SHA256.hash(data: data)))
        #expect(reported == data.count)
    }

    @Test("Small files are read in full by the sample; larger files only at both ends")
    func sampleDigest() throws {
        let tmp = try TemporaryDirectory()
        let hasher = FileHasher(sampleLength: 1_000)
        let small = bytes(2_000, seed: 1)
        let smallFile = try write(small, "small.bin", in: tmp)
        let smallSample = try hasher.sampleDigest(of: smallFile, size: Int64(small.count))
        #expect(smallSample.isComplete)
        #expect(smallSample.digest == FileHasher.hex(SHA256.hash(data: small)))

        var large = bytes(10_000, seed: 1)
        let largeFile = try write(large, "large.bin", in: tmp)
        let before = try hasher.sampleDigest(of: largeFile, size: Int64(large.count))
        #expect(!before.isComplete)
        // Changing the middle doesn't change the sample; changing the end does.
        large[5_000] ^= 0xFF
        try large.write(to: largeFile)
        #expect(try hasher.sampleDigest(of: largeFile, size: Int64(large.count)).digest == before.digest)
        large[9_999] ^= 0xFF
        try large.write(to: largeFile)
        #expect(try hasher.sampleDigest(of: largeFile, size: Int64(large.count)).digest != before.digest)
    }

    @Test("A file shorter than expected is reported as changed")
    func sizeMismatch() throws {
        let tmp = try TemporaryDirectory()
        let file = try write(bytes(500, seed: 2), "a.bin", in: tmp)
        #expect(throws: FileHasher.HashingError.self) {
            try FileHasher().fullDigest(of: file, expectedSize: 600) { _ in }
        }
    }
}

// MARK: - Finding duplicates

@Suite("Duplicate finder")
struct DuplicateFinderTests {
    @Test("Finds exact copies, and rules out files that differ only at the end or only in the middle")
    func findsExactCopies() async throws {
        let tmp = try TemporaryDirectory()
        let photo = bytes(50_000, seed: 1)
        try write(photo, "Photos/photo.jpg", in: tmp)
        try write(photo, "Downloads/photo copy.jpg", in: tmp)
        try write(photo, "Backup/2024/photo.jpg", in: tmp)

        var differentEnd = photo
        differentEnd[differentEnd.count - 1] ^= 0xFF
        try write(differentEnd, "Other/different-end.jpg", in: tmp)
        var differentMiddle = photo
        differentMiddle[25_000] ^= 0xFF
        try write(differentMiddle, "Other/different-middle.jpg", in: tmp)

        let note = bytes(3_000, seed: 9)
        try write(note, "a/note.txt", in: tmp)
        try write(note, "b/note.txt", in: tmp)
        try write(bytes(3_000, seed: 10), "c/other-note.txt", in: tmp)

        let (sizeGroups, outcome) = try await duplicates(in: try await scan(tmp.url), home: tmp.path("home"))
        #expect(sizeGroups.candidateCount == 8)
        let groups = outcome.groups.sorted { $0.logicalSize > $1.logicalSize }
        #expect(groups.count == 2)
        #expect(names(groups[0]) == ["2024/photo.jpg", "Downloads/photo copy.jpg", "Photos/photo.jpg"])
        #expect(groups[0].digest == FileHasher.hex(SHA256.hash(data: photo)))
        #expect(names(groups[1]) == ["a/note.txt", "b/note.txt"])
        #expect(outcome.unreadableCount == 0)
        #expect(outcome.changedCount == 0)
    }

    @Test("Empty files, small files, hidden files and the Library folder are left out unless asked")
    func filters() async throws {
        let tmp = try TemporaryDirectory()
        let home = tmp.url
        let big = bytes(20_000, seed: 4)
        try write(big, "Documents/big.bin", in: tmp)
        try write(big, "Library/Application Support/App/big.bin", in: tmp)
        try write(big, ".hidden/big.bin", in: tmp)
        try write(bytes(100, seed: 5), "Documents/tiny.bin", in: tmp)
        try write(bytes(100, seed: 5), "Desktop/tiny.bin", in: tmp)
        try write(Data(), "Documents/empty-a", in: tmp)
        try write(Data(), "Documents/empty-b", in: tmp)
        let result = try await scan(tmp.url)

        let (_, defaults) = try await duplicates(in: result, home: home) { $0.minimumSize = 1_000 }
        #expect(defaults.groups.isEmpty, "Library and hidden copies are left out, and tiny files are too small")

        let (_, withLibrary) = try await duplicates(in: result, home: home) {
            $0.minimumSize = 1_000
            $0.includeLibrary = true
        }
        #expect(withLibrary.groups.map { $0.files.count } == [2])

        let (_, everything) = try await duplicates(in: result, home: home) {
            $0.minimumSize = 1
            $0.includeLibrary = true
            $0.includeHidden = true
        }
        #expect(everything.groups.map { $0.files.count }.sorted() == [2, 3])
        #expect(!everything.groups.contains { $0.logicalSize == 0 }, "Empty files are never duplicates")
    }

    @Test("Hard links to the same file aren't duplicates")
    func hardLinks() async throws {
        let tmp = try TemporaryDirectory()
        let data = bytes(10_000, seed: 6)
        let original = try write(data, "a/original.bin", in: tmp)
        try FileManager.default.createDirectory(at: tmp.path("b"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: original, to: tmp.path("b/link.bin"))
        try write(data, "c/copy.bin", in: tmp)

        let (_, outcome) = try await duplicates(in: try await scan(tmp.url), home: tmp.path("home"))
        #expect(outcome.groups.count == 1)
        let group = try #require(outcome.groups.first)
        #expect(group.files.count == 2, "The hard link is the same file as the original")
        #expect(group.files.contains { $0.path.hasSuffix("c/copy.bin") })
    }

    @Test("Files that changed since the scan are left out")
    func changedSinceScan() async throws {
        let tmp = try TemporaryDirectory()
        let data = bytes(10_000, seed: 7)
        try write(data, "a.bin", in: tmp)
        try write(data, "b.bin", in: tmp)
        let changing = try write(data, "c.bin", in: tmp)
        let result = try await scan(tmp.url)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: changing.path)
        let (_, outcome) = try await duplicates(in: result, home: tmp.path("home"))
        #expect(outcome.changedCount == 1)
        #expect(outcome.groups.map { $0.files.map(\.name) } == [["a.bin", "b.bin"]])
    }

    @Test("A cancelled search stops")
    func cancellation() async throws {
        let tmp = try TemporaryDirectory()
        let data = bytes(10_000, seed: 8)
        for index in 0..<20 { try write(data, "f\(index).bin", in: tmp) }
        let result = try await scan(tmp.url)
        var criteria = DuplicateSearchCriteria()
        criteria.minimumSize = 1
        let groups = try criteria.sizeGroups(in: ScanFileIndex.make(from: result), homeDirectory: tmp.path("home"))
        #expect(groups.candidateCount == 20)

        let task = Task {
            try await DuplicateFinder().findDuplicates(in: groups.groups, progress: { _ in })
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

// MARK: - Choosing copies

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func dupFile(_ path: String, modified: Date?, size: Int64 = 1_000, mayShare: Bool = false) -> DuplicateFile {
    let name = (path as NSString).lastPathComponent
    return DuplicateFile(
        path: path,
        node: .leaf(name: name, kind: .file, category: .images, flags: [], logicalSize: size, allocatedSize: size, modificationDate: modified),
        fileIdentifier: nil,
        mayShareStorage: mayShare,
        isHidden: false
    )
}

private func sampleGroups() -> [DuplicateGroup] {
    [
        DuplicateGroup(id: "1000:aa", logicalSize: 1_000, files: [
            dupFile("/Home/Backup/2020/photo.jpg", modified: now.addingTimeInterval(-400 * 86_400)),
            dupFile("/Home/Downloads/photo.jpg", modified: now),
            dupFile("/Home/Photos/photo.jpg", modified: now.addingTimeInterval(-10 * 86_400)),
        ]),
        DuplicateGroup(id: "500:bb", logicalSize: 500, files: [
            dupFile("/Home/Downloads/song.mp3", modified: nil, size: 500),
            dupFile("/Home/Music/Album/song.mp3", modified: now, size: 500, mayShare: true),
        ]),
    ]
}

@Suite("Duplicate selection")
struct DuplicateSelectionTests {
    @Test("Keep rules choose one copy, breaking ties by path")
    func keepRules() throws {
        let photos = sampleGroups()[0].files
        #expect(DuplicateKeepRule.newest.keeper(in: photos)?.path == "/Home/Downloads/photo.jpg")
        #expect(DuplicateKeepRule.oldest.keeper(in: photos)?.path == "/Home/Backup/2020/photo.jpg")
        #expect(DuplicateKeepRule.shortestPath.keeper(in: photos)?.path == "/Home/Photos/photo.jpg")

        let songs = sampleGroups()[1].files
        #expect(DuplicateKeepRule.newest.keeper(in: songs)?.path == "/Home/Music/Album/song.mp3")
        // A file without a date has an unknown age, so it isn't treated as the oldest.
        #expect(DuplicateKeepRule.oldest.keeper(in: songs)?.path == "/Home/Music/Album/song.mp3")
    }

    @Test("Selecting extra copies leaves exactly one copy in every group")
    func extraCopies() {
        let groups = sampleGroups()
        for rule in DuplicateKeepRule.allCases {
            let selected = Set(DuplicateSelection.extraCopies(in: groups, keeping: rule).map(\.path))
            for group in groups {
                #expect(group.files.filter { !selected.contains($0.path) }.count == 1)
            }
        }
    }

    @Test("Selecting by folder only touches groups with a copy in that folder")
    func byFolder() {
        let groups = sampleGroups()
        let outsidePhotos = DuplicateSelection.copies(outside: "/Home/Photos", in: groups).map(\.path)
        #expect(outsidePhotos == ["/Home/Backup/2020/photo.jpg", "/Home/Downloads/photo.jpg"])

        let insideDownloads = DuplicateSelection.copies(inside: "/Home/Downloads", in: groups).map(\.path)
        #expect(insideDownloads == ["/Home/Downloads/photo.jpg", "/Home/Downloads/song.mp3"])

        #expect(DuplicateSelection.copies(inside: "/Elsewhere", in: groups).isEmpty)
    }

    @Test("Advice lists the copies each file depends on, keeps one when all are selected, and keeps unknown files")
    func advice() throws {
        let groups = sampleGroups()
        let photos = groups[0].files
        let songs = groups[1].files
        let stray = dupFile("/Home/stray.bin", modified: now)

        let partial = DuplicateSelection.advice(for: [photos[0].selectedItem, photos[1].selectedItem], groups: groups)
        #expect(partial.requiredCopies[photos[0].path]?.map(\.path) == [photos[2].path])
        #expect(partial.requiredCopies[photos[1].path]?.map(\.path) == [photos[2].path])

        let all = DuplicateSelection.advice(for: songs.map(\.selectedItem) + [stray.selectedItem], groups: groups, fallbackRule: .newest)
        // The newest song is kept; the other depends on it.
        #expect(all.requiredCopies[songs[1].path] == [])
        #expect(all.requiredCopies[songs[0].path]?.map(\.path) == [songs[1].path])
        // A file no longer in any group may be the only copy, so it's kept.
        #expect(all.requiredCopies[stray.path] == [])
        #expect(all.notes.contains { $0.contains("APFS") } == false, "The clone is the copy being kept")

        let clone = DuplicateSelection.advice(for: [songs[1].selectedItem], groups: groups)
        #expect(clone.notes.contains { $0.contains("APFS clones") })

        let plan = CleanupPlan(selection: songs.map(\.selectedItem), source: .duplicates, advice: all)
        #expect(plan.itemsWithoutRemainingCopy.map(\.path) == [songs[1].path])
        #expect(plan.warnings().contains { $0.contains("always keeps one copy") })
    }

    @Test("Removing files updates totals and dissolves groups left with one copy")
    func removal() {
        let groups = sampleGroups()
        let outcome = DuplicateSearchOutcome(groups: groups, comparedCount: 5, unreadableCount: 0, changedCount: 0, bytesRead: 0)
        let report = DuplicateReport(
            resultID: UUID(), criteria: DuplicateSearchCriteria(), generatedAt: now,
            sizeGroups: DuplicateSizeGroups(groups: [], consideredCount: 5), outcome: outcome
        )
        #expect(report.extraCopyCount == 3)
        #expect(report.reclaimableBytes == 2_500)
        #expect(report.groups.map(\.id) == ["1000:aa", "500:bb"])

        let updated = report.removing(paths: ["/Home/Downloads/song.mp3", "/Home/Photos/photo.jpg"])
        #expect(updated.groups.map(\.id) == ["1000:aa"])
        #expect(updated.groups[0].files.count == 2)
        #expect(updated.reclaimableBytes == 1_000)
    }
}

// MARK: - The engine keeps one copy

@Suite("Cleanup engine with duplicates")
struct DuplicateCleanupEngineTests {
    private struct Fixture {
        let tmp: TemporaryDirectory
        let root: URL
        let history = InMemoryHistory()

        init() throws {
            tmp = try TemporaryDirectory()
            root = try tmp.makeDirectory("root")
        }

        var engine: SafeCleanupEngine {
            SafeCleanupEngine(
                trash: FakeTrash(trashDirectory: tmp.path("FakeTrash")),
                policy: PathSafetyPolicy(homeDirectory: tmp.path("home"), protectedPrefixes: []),
                history: history,
                access: FixedLocationAccess(root: root)
            )
        }
    }

    @Test("A copy is moved only while another copy still exists unchanged")
    func requiredCopies() async throws {
        let fixture = try Fixture()
        let data = bytes(5_000, seed: 1)
        let keeper = try write(data, "root/keep/a.bin", in: fixture.tmp)
        let copy = try write(data, "root/copies/a.bin", in: fixture.tmp)
        let keeperIdentity = try selectedItem(at: keeper).identity
        let copyItem = try selectedItem(at: copy)

        let plan = CleanupPlan(selection: [copyItem], source: .duplicates, advice: CleanupAdvice(requiredCopies: [copy.path: [keeperIdentity]]))
        let report = await fixture.engine.execute(plan, progress: { _ in })
        #expect(report.trashed.map(\.item.path) == [copy.path])
        #expect(FileManager.default.fileExists(atPath: keeper.path))
        #expect(await fixture.history.records.first?.source == .duplicates)
    }

    @Test("If the other copy was deleted or changed, the file stays")
    func keeperMissingOrChanged() async throws {
        let fixture = try Fixture()
        let data = bytes(5_000, seed: 2)
        let deletedKeeper = try write(data, "root/one/keeper.bin", in: fixture.tmp)
        let firstCopy = try write(data, "root/one/copy.bin", in: fixture.tmp)
        let changedKeeper = try write(data, "root/two/keeper.bin", in: fixture.tmp)
        let secondCopy = try write(data, "root/two/copy.bin", in: fixture.tmp)
        let onlyCopy = try write(data, "root/three/only.bin", in: fixture.tmp)

        let advice = CleanupAdvice(requiredCopies: [
            firstCopy.path: [try selectedItem(at: deletedKeeper).identity],
            secondCopy.path: [try selectedItem(at: changedKeeper).identity],
            onlyCopy.path: [],
        ])
        let items = try [firstCopy, secondCopy, onlyCopy].map(selectedItem(at:))
        try FileManager.default.removeItem(at: deletedKeeper)
        try bytes(5_001, seed: 3).write(to: changedKeeper)

        let report = await fixture.engine.execute(CleanupPlan(selection: items, source: .duplicates, advice: advice), progress: { _ in })
        #expect(report.trashed.isEmpty)
        #expect(report.notTrashed.count == 3)
        for url in [firstCopy, secondCopy, onlyCopy] {
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        let messages = report.results.compactMap(\.message)
        #expect(messages.filter { $0.contains("No other copy could be confirmed") }.count == 2)
        #expect(messages.contains { $0.contains("Every copy of this file was selected") })
    }

    @Test("Excluding items in the review keeps the advice")
    func excludingKeepsAdvice() throws {
        let plan = CleanupPlan(
            selection: [dupFile("/r/a", modified: now).selectedItem, dupFile("/r/b", modified: now).selectedItem],
            source: .duplicates,
            advice: CleanupAdvice(notes: ["note"], requiredCopies: ["/r/a": []])
        )
        let reduced = plan.excluding(["/r/b"])
        #expect(reduced.advice.notes == ["note"])
        #expect(reduced.advice.requiredCopies["/r/a"] == [])
    }
}

// MARK: - View model

@Suite("Duplicates view model")
@MainActor
struct DuplicatesViewModelTests {
    @Test("Searches a scan, always leaves one copy unchecked, and updates after files move to the Trash")
    func searchAndCheck() async throws {
        let tmp = try TemporaryDirectory()
        let data = bytes(20_000, seed: 1)
        try write(data, "a/file.bin", in: tmp)
        try write(data, "b/file.bin", in: tmp)
        try write(data, "c/file.bin", in: tmp)
        let other = bytes(20_000, seed: 2)
        try write(other, "a/other.bin", in: tmp)
        try write(other, "b/other.bin", in: tmp)
        let result = try await scan(tmp.url)

        let selection = FileSelectionModel()
        let model = DuplicatesViewModel(selection: selection, finder: DuplicateFinder(), homeDirectory: tmp.path("home"))
        model.criteria.minimumSize = 1
        model.start(for: result)
        #expect(model.isSearching)
        await model.waitForSearch()

        let report = try #require(model.report(for: result))
        #expect(report.groups.map { $0.files.count } == [3, 2])
        let triple = report.groups[0]

        // Checking every copy one by one stops at the last one.
        for file in triple.files { model.setChecked(file, in: triple, true) }
        #expect(model.checkedCount(in: triple) == 2)
        #expect(!model.canCheck(triple.files[2], in: triple))

        model.checkExtraCopies(keeping: .shortestPath)
        #expect(selection.count == 3)
        for group in report.groups { #expect(model.checkedCount(in: group) == group.files.count - 1) }

        model.keepOnly(triple.files[1], in: triple)
        #expect(!model.isChecked(triple.files[1]))
        #expect(model.isChecked(triple.files[0]) && model.isChecked(triple.files[2]))

        // Another module moves one copy of the pair to the Trash: the pair is no longer a duplicate,
        // so its remaining copy is unchecked.
        let pair = report.groups[1]
        model.itemsWereRemoved([pair.files[0].path])
        let updated = try #require(model.report(for: result))
        #expect(updated.groups.count == 1)
        #expect(!selection.isSelected(pair.files[1].path))
        #expect(selection.count == 2)

        // A new scan's result never shows this report.
        let rescanned = try await scan(tmp.url)
        #expect(model.report(for: rescanned) == nil)
        if case .idle = model.phase(for: rescanned) {} else { Issue.record("Expected idle for a different scan") }
    }

    @Test("A stopped search can be started again")
    func cancel() async throws {
        let tmp = try TemporaryDirectory()
        for index in 0..<30 { try write(bytes(50_000, seed: 1), "f\(index).bin", in: tmp) }
        let result = try await scan(tmp.url)
        let model = DuplicatesViewModel(selection: FileSelectionModel(), finder: DuplicateFinder(concurrency: 1), homeDirectory: tmp.path("home"))
        model.criteria.minimumSize = 1
        model.start(for: result)
        model.cancel()
        await model.waitForSearch()
        if case .cancelled = model.phase(for: result) {} else { Issue.record("Expected cancelled") }

        model.start(for: result)
        await model.waitForSearch()
        #expect(model.report(for: result)?.groups.first?.files.count == 30)
    }
}

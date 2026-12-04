import Foundation
import Testing
@testable import MacCare

/// A temporary folder with a `.Trash` inside, resolved so paths match what macOS reports.
private struct TrashFixture {
    let tmp: TemporaryDirectory
    let root: URL
    let trash: URL

    init() throws {
        tmp = try TemporaryDirectory()
        root = tmp.url.resolvingSymlinksInPath()
        trash = root.appending(path: ".Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    @discardableResult
    func makeFile(_ path: String, size: Int = 1_000) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: size).write(to: url)
        return url
    }

    func service() -> TrashFolderService { TrashFolderService(trashFolder: trash) }
}

private func listed(_ contents: TrashContents) -> [TrashItem] {
    if case .items(let items) = contents { return items }
    return []
}

// MARK: - Listing and deleting

@Suite("Trash folder")
struct TrashFolderServiceTests {
    @Test func listsWhatsDirectlyInTheTrash() async throws {
        let fixture = try TrashFixture()
        try fixture.makeFile(".Trash/Report.pdf", size: 5_000)
        try fixture.makeFile(".Trash/Old Project/src/main.swift", size: 20_000)
        try fixture.makeFile(".Trash/.DS_Store", size: 10)
        try FileManager.default.createSymbolicLink(at: fixture.trash.appending(path: "Shortcut"), withDestinationURL: fixture.root)

        let items = listed(await fixture.service().contents())
        #expect(Set(items.map(\.name)) == ["Report.pdf", "Old Project", "Shortcut"], "Finder's .DS_Store isn't listed, nor anything nested")

        let report = try #require(items.first { $0.name == "Report.pdf" })
        #expect(report.kind == .file)
        #expect((report.allocatedSize ?? 0) >= 5_000)
        #expect(report.fileIdentifier != nil)

        let project = try #require(items.first { $0.name == "Old Project" })
        #expect(project.kind == .directory)
        #expect(project.allocatedSize == nil, "Folders are measured afterwards")
        #expect((await fixture.service().size(of: project) ?? 0) >= 20_000)

        #expect(items.first { $0.name == "Shortcut" }?.kind == .symlink)
    }

    @Test func anEmptyOrMissingTrashHasNothing() async throws {
        let fixture = try TrashFixture()
        #expect(listed(await fixture.service().contents()).isEmpty)
        let missing = TrashFolderService(trashFolder: fixture.root.appending(path: "Nowhere"))
        #expect(listed(await missing.contents()).isEmpty, "A Trash never used may not exist yet")
    }

    @Test func aTrashMacCareCantReadSaysSo() async throws {
        let fixture = try TrashFixture()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fixture.trash.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.trash.path) }
        guard case .noAccess = await fixture.service().contents() else {
            Issue.record("Expected no access")
            return
        }
    }

    @Test func readsItemsItKnowsThePathOf() async throws {
        let fixture = try TrashFixture()
        let report = try fixture.makeFile(".Trash/Report.pdf", size: 5_000)
        let nested = try fixture.makeFile(".Trash/Folder/Inner.txt")
        let outside = try fixture.makeFile("Documents/Notes.txt")
        let paths = [report.path, report.path, nested.path, outside.path, fixture.trash.appending(path: "Gone.txt").path]

        let items = await fixture.service().items(atPaths: paths)
        #expect(items.map(\.name) == ["Report.pdf"], "Only items directly in the Trash that are still there, once each")
        #expect(items.first?.fileIdentifier != nil)
    }

    @Test func deletesItemsForGood() async throws {
        let fixture = try TrashFixture()
        try fixture.makeFile(".Trash/Report.pdf")
        try fixture.makeFile(".Trash/Old Project/a.txt")
        let items = listed(await fixture.service().contents())

        let results = await fixture.service().delete(items)
        #expect(results.allSatisfy { $0.isDeleted })
        #expect(listed(await fixture.service().contents()).isEmpty)
    }

    @Test func neverDeletesAnythingOutsideTheTrash() async throws {
        let fixture = try TrashFixture()
        let outside = try fixture.makeFile("Documents/Keep.txt")
        let nested = try fixture.makeFile(".Trash/Folder/Inner.txt")
        func item(_ url: URL) -> TrashItem {
            TrashItem(url: url, kind: .file, fileIdentifier: nil, trashedDate: nil, allocatedSize: 1)
        }

        let results = await fixture.service().delete([item(outside), item(nested), item(fixture.trash)])
        #expect(results.allSatisfy { !$0.isDeleted })
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: nested.path), "Only items directly in the Trash, as Finder shows them")
        #expect(FileManager.default.fileExists(atPath: fixture.trash.path))
    }

    @Test func leavesAnItemThatChangedSinceItWasListed() async throws {
        let fixture = try TrashFixture()
        let file = try fixture.makeFile(".Trash/Report.pdf")
        let listedItem = try #require(listed(await fixture.service().contents()).first)

        // Something else takes its name.
        try FileManager.default.removeItem(at: file)
        try fixture.makeFile(".Trash/Report.pdf")
        let results = await fixture.service().delete([listedItem])
        #expect(!results[0].isDeleted)
        #expect(FileManager.default.fileExists(atPath: file.path))

        try FileManager.default.removeItem(at: file)
        let gone = await fixture.service().delete([listedItem])
        #expect(gone[0].outcome == .failed("It's no longer in the Trash."))
    }
}

// MARK: - The Trash screen

@Suite("Trash screen")
@MainActor
struct TrashViewModelTests {
    /// A file MacCare moved from Documents to the Trash, with its history record.
    private func setUp() async throws -> (TrashFixture, TrashViewModel, CleanupHistoryViewModel, URL) {
        let fixture = try TrashFixture()
        let original = try fixture.makeFile("Documents/Notes.txt", size: 3_000)
        let selected = try selectedItem(at: original)
        let fileID = try original.resourceValues(forKeys: [.fileIdentifierKey]).fileIdentifier
        let trashed = fixture.trash.appending(path: "Notes.txt")
        try FileManager.default.moveItem(at: original, to: trashed)
        try fixture.makeFile(".Trash/Someone Else's.zip", size: 2_000)

        let repository = InMemoryHistory()
        try await repository.append([
            CleanupRecord(result: CleanupItemResult(item: selected, status: .trashed(trashed), fileIdentifier: fileID), source: .fileBrowser, date: Date()),
        ])
        let restorer = TrashRestorer(policy: PathSafetyPolicy(homeDirectory: fixture.root.appending(path: "home"), protectedPrefixes: []))
        let history = CleanupHistoryViewModel(history: repository, restorer: restorer, actions: RecordingFileActions(), errors: ErrorCenter())
        history.grantedRoots = { [fixture.root] }
        let model = TrashViewModel(service: fixture.service(), history: history, actions: RecordingFileActions())
        await model.load()
        return (fixture, model, history, original)
    }

    @Test func knowsWhichItemsMacCareMoved() async throws {
        let (fixture, model, _, original) = try await setUp()
        defer { withExtendedLifetime(fixture) {} }
        #expect(model.state == .loaded)
        let notes = try #require(model.items.first { $0.name == "Notes.txt" })
        let other = try #require(model.items.first { $0.name == "Someone Else's.zip" })

        #expect(model.originalFolder(of: notes) == original.deletingLastPathComponent().path)
        #expect(model.canPutBack(notes))
        #expect(model.originalFolder(of: other) == nil, "Only Finder knows where other items came from")
        #expect(!model.canPutBack(other))
        #expect(model.totalBytes >= 5_000)
    }

    @Test func putsBackItemsMacCareMoved() async throws {
        let (fixture, model, _, original) = try await setUp()
        defer { withExtendedLifetime(fixture) {} }

        await model.putBack(model.items)
        #expect(FileManager.default.fileExists(atPath: original.path), "Notes.txt is back in Documents")
        #expect(model.putBackResults?.count == 1, "Only the item MacCare moved is put back")
        #expect(model.items.map(\.name) == ["Someone Else's.zip"])
    }

    @Test func deletesOnlyAfterYouConfirm() async throws {
        let (fixture, model, history, _) = try await setUp()
        defer { withExtendedLifetime(fixture) {} }
        var deleted: [String] = []
        model.onItemsDeleted = { deleted = $0 }
        let notes = try #require(model.items.first { $0.name == "Notes.txt" })

        model.requestDeletion(of: [notes])
        #expect(model.pendingDeletion == [notes])
        #expect(model.items.count == 2, "Nothing is deleted until you confirm")
        #expect(model.deletionSummary([notes]).hasSuffix("will be deleted immediately. You can't undo this."))

        await model.confirmDeletion([notes])
        #expect(model.pendingDeletion == nil)
        #expect(model.items.map(\.name) == ["Someone Else's.zip"])
        #expect(deleted == [notes.path])
        #expect(model.deletionResults == nil, "Nothing failed")
        let record = try #require(history.records.first)
        #expect(history.state(of: record) == .gone, "Cleanup History sees it's gone")
    }

    @Test func showsTheItemsMacCareMovedWhenMacOSWontListTheTrash() async throws {
        let (fixture, _, history, _) = try await setUp()
        defer { withExtendedLifetime(fixture) {} }
        let model = TrashViewModel(service: ProtectedTrash(fixture.service()), history: history, actions: RecordingFileActions())
        await model.load()

        #expect(model.state == .loaded)
        #expect(model.showsOnlyMacCareItems)
        let notes = try #require(model.items.first)
        #expect(model.items.map(\.name) == ["Notes.txt"], "Items MacCare didn't move can't be found without listing")
        #expect(model.canPutBack(notes))

        await model.confirmDeletion([notes])
        #expect(model.items.isEmpty, "Deleting still works by path")
        #expect(model.showsOnlyMacCareItems)
    }

    @Test func cancellingDeletesNothing() async throws {
        let (fixture, model, _, _) = try await setUp()
        defer { withExtendedLifetime(fixture) {} }
        model.requestDeletion(of: model.items)
        model.pendingDeletion = nil
        await model.confirmDeletion([])
        #expect(model.items.count == 2)
    }

    @Test func confirmingDeletesEvenAfterTheConfirmationIsDismissed() async throws {
        let (fixture, model, _, _) = try await setUp()
        defer { withExtendedLifetime(fixture) {} }
        let notes = try #require(model.items.first { $0.name == "Notes.txt" })
        model.requestDeletion(of: [notes])
        // SwiftUI dismisses the alert, clearing what it showed, before its button's action runs.
        model.pendingDeletion = nil
        await model.confirmDeletion([notes])
        #expect(model.items.map(\.name) == ["Someone Else's.zip"])
    }

    @Test func summarizesWhatWillBeDeleted() async throws {
        let (fixture, model, _, _) = try await setUp()
        defer { withExtendedLifetime(fixture) {} }
        let item = { (name: String) in TrashItem(url: URL(filePath: "/t/\(name)"), kind: .file, fileIdentifier: nil, trashedDate: nil, allocatedSize: 1_000_000) }
        #expect(model.deletionSummary([item("A")]).hasPrefix("“A” (1 MB) will be deleted"))
        #expect(model.deletionSummary([item("A"), item("B"), item("C")]).hasPrefix("“A”, “B” and 1 more (3 MB) will be deleted"))
    }
}

/// A Trash that macOS won't list, but whose items can still be read by path.
private struct ProtectedTrash: TrashManaging {
    let base: TrashFolderService
    init(_ base: TrashFolderService) { self.base = base }

    func contents() async -> TrashContents { .noAccess }
    func items(atPaths paths: [String]) async -> [TrashItem] { await base.items(atPaths: paths) }
    func size(of item: TrashItem) async -> Int64? { await base.size(of: item) }
    func delete(_ items: [TrashItem]) async -> [PermanentDeletionResult] { await base.delete(items) }
}

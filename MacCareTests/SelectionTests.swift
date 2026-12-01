import Foundation
import Testing
@testable import MacCare

private func item(
    _ path: String,
    kind: FileNode.Kind = .file,
    size: Int64 = 100,
    category: FileCategory = .other,
    known: Bool = true,
    hidden: Bool = false,
    modified: Date? = nil
) -> SelectedItem {
    SelectedItem(
        identity: FileIdentity(path: path, kind: kind, fileIdentifier: nil, logicalSize: nil, modificationDate: modified),
        name: (path as NSString).lastPathComponent,
        category: category,
        allocatedSize: size,
        isSizeKnown: known,
        isHidden: hidden
    )
}

@Suite("Selection")
struct SelectionTests {
    @Test("Items inside a selected folder are nested; similarly named siblings are not")
    func topLevel() {
        let items = [
            item("/a/b", kind: .directory, size: 1_000),
            item("/a/b/c.txt"),
            item("/a/b/deep/d.txt"),
            item("/a/b c.txt"),
            item("/a/bc"),
        ]
        let split = SelectionMath.topLevel(items)
        #expect(Set(split.nested.map(\.path)) == ["/a/b/c.txt", "/a/b/deep/d.txt"])
        #expect(Set(split.kept.map(\.path)) == ["/a/b", "/a/b c.txt", "/a/bc"])
    }

    @Test("Selection totals count nested items once, survive re-sorting, and update")
    @MainActor
    func selectionModel() {
        let model = FileSelectionModel()
        let folder = item("/x/folder", kind: .directory, size: 1_000)
        let inner = item("/x/folder/inner", size: 400)
        let other = item("/x/other", size: 50)

        model.select([other, inner, folder])
        #expect(model.count == 3)
        #expect(model.totalBytes == 1_050)

        // Selection is keyed by path, so the order rows are shown in is irrelevant.
        for path in [folder, inner, other].reversed().map(\.path) {
            #expect(model.isSelected(path))
        }

        model.toggle(folder)
        #expect(model.totalBytes == 450)

        model.deselect(paths: [inner.path])
        #expect(model.totalBytes == 50)

        model.setSelected(item("/x/unmeasured", kind: .directory, size: 0, known: false), true)
        #expect(model.hasUnmeasuredItems)

        model.refresh([item("/x/unmeasured", kind: .directory, size: 700)])
        #expect(!model.hasUnmeasuredItems)
        #expect(model.totalBytes == 750)

        model.clear()
        #expect(model.isEmpty)
        #expect(model.totalBytes == 0)
    }

    @Test("Bulk criteria match the right items")
    func bulkCriteria() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let old = now.addingTimeInterval(-200 * 86_400)
        let recent = now.addingTimeInterval(-5 * 86_400)
        let photo = item("/p/photo.JPG", size: 5_000, category: .images, modified: old)
        let doc = item("/p/doc.pdf", size: 50, category: .documents, modified: recent)
        let folder = item("/p/Images", kind: .directory, size: 9_000, category: .images, modified: old)
        let unmeasured = item("/p/Big", kind: .directory, size: 0, known: false)

        #expect(BulkSelectionCriterion.category(.images).matches(photo, now: now))
        #expect(!BulkSelectionCriterion.category(.images).matches(folder, now: now))
        #expect(BulkSelectionCriterion.fileExtension("jpg").matches(photo, now: now))
        #expect(BulkSelectionCriterion.atLeast(bytes: 1_000).matches(folder, now: now))
        #expect(!BulkSelectionCriterion.atLeast(bytes: 1_000).matches(doc, now: now))
        #expect(!BulkSelectionCriterion.atLeast(bytes: 0).matches(unmeasured, now: now))
        #expect(BulkSelectionCriterion.notModifiedInDays(180).matches(photo, now: now))
        #expect(!BulkSelectionCriterion.notModifiedInDays(180).matches(doc, now: now))
        #expect(!BulkSelectionCriterion.notModifiedInDays(180).matches(folder, now: now))

        let extensions = BulkSelectionCriterion.commonExtensions(in: [photo, doc, item("/p/b.jpg"), folder])
        #expect(extensions.first?.ext == "jpg")
        #expect(extensions.first?.count == 2)
    }

    @Test("Cleanup plans drop nested items, sort by size, and can exclude items")
    func cleanupPlan() {
        let plan = CleanupPlan(selection: [
            item("/u/small", size: 10),
            item("/u/dir", kind: .directory, size: 500),
            item("/u/dir/inside", size: 200),
            item("/u/big", size: 300),
        ], source: .fileBrowser)

        #expect(plan.items.map(\.path) == ["/u/dir", "/u/big", "/u/small"])
        #expect(plan.coveredByParentCount == 1)
        #expect(plan.totalBytes == 810)
        #expect(plan.excluding(["/u/big"]).totalBytes == 510)
    }

    @Test("Cleanup warnings flag folders, apps, Library items and hidden files")
    func cleanupWarnings() {
        let home = URL(filePath: "/Users/tester")
        let plan = CleanupPlan(selection: [
            item("/Users/tester/Projects/build", kind: .directory),
            item("/Applications/Tool.app", kind: .package, category: .applications),
            item("/Users/tester/Library/Caches/thing"),
            item("/Users/tester/.hidden", hidden: true),
        ], source: .storageAnalyzer)

        let warnings = plan.warnings(homeDirectory: home).joined(separator: "\n")
        #expect(warnings.contains("folder"))
        #expect(warnings.contains("application"))
        #expect(warnings.contains("Library"))
        #expect(warnings.contains("hidden"))

        #expect(CleanupPlan(selection: [item("/Users/tester/a.txt")], source: .fileBrowser).warnings(homeDirectory: home).isEmpty)
    }
}

@Suite("FileOperationsModel")
@MainActor
struct FileOperationsModelTests {
    @Test("Review, then confirm: moves the included items, keeps excluded ones, and updates the selection")
    func reviewAndConfirm() async throws {
        let tmp = try TemporaryDirectory()
        let root = try tmp.makeDirectory("root")
        let keep = try tmp.makeFile("root/keep.bin", size: 10)
        let remove = try tmp.makeFile("root/remove.bin", size: 10)
        let history = InMemoryHistory()
        let engine = SafeCleanupEngine(
            trash: FakeTrash(trashDirectory: tmp.path("FakeTrash")),
            policy: PathSafetyPolicy(homeDirectory: tmp.path("home"), protectedPrefixes: []),
            history: history,
            access: FixedLocationAccess(root: root)
        )
        let operations = FileOperationsModel(
            source: .fileBrowser, actions: RecordingFileActions(), engine: engine,
            metadataReader: FileMetadataService(), sizer: FolderSizeCalculator(), errors: ErrorCenter()
        )
        var notified: [String] = []
        operations.onItemsTrashed = { notified = $0 }

        let items = [try selectedItem(at: keep), try selectedItem(at: remove)]
        operations.selection.select(items)
        operations.reviewSelectionForTrash()
        guard case .reviewing(let plan) = operations.cleanupStage else {
            Issue.record("Expected review stage")
            return
        }
        #expect(plan.items.count == 2)
        #expect(FileManager.default.fileExists(atPath: remove.path), "Nothing moves before confirmation")

        operations.confirmCleanup(excluding: [keep.path])
        await operations.waitForCleanup()

        guard case .finished(let report) = operations.cleanupStage else {
            Issue.record("Expected finished stage")
            return
        }
        #expect(report.trashed.map(\.item.path) == [remove.path])
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(!FileManager.default.fileExists(atPath: remove.path))
        #expect(notified == [remove.path])
        #expect(operations.selection.isSelected(keep.path))
        #expect(!operations.selection.isSelected(remove.path))

        operations.dismissCleanup()
        #expect(operations.cleanupStage.map { _ in true } == nil)
    }

    @Test("Finder actions are forwarded, and a failed open is reported")
    func actions() {
        let actions = RecordingFileActions()
        let errors = ErrorCenter()
        let operations = FileOperationsModel(
            source: .fileBrowser, actions: actions,
            engine: SafeCleanupEngine(trash: FakeTrash(trashDirectory: URL(filePath: "/nonexistent")), policy: PathSafetyPolicy(),
                                      history: InMemoryHistory(), access: FixedLocationAccess(roots: [])),
            metadataReader: FileMetadataService(), sizer: FolderSizeCalculator(), errors: errors
        )
        let url = URL(filePath: "/tmp/example.txt")

        operations.revealInFinder([url])
        operations.copyPaths([url])
        #expect(actions.revealed == [[url]])
        #expect(actions.copied == [[url]])

        actions.openResult = false
        operations.open(url)
        #expect(errors.current != nil)

        operations.toggleQuickLook([url])
        #expect(operations.quickLookURL == url)
        operations.toggleQuickLook([url])
        #expect(operations.quickLookURL == nil)
    }
}

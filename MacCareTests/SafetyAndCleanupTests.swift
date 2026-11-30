import Foundation
import Testing
@testable import MacCare

@Suite("PathSafetyPolicy")
struct PathSafetyPolicyTests {
    private let policy = PathSafetyPolicy(homeDirectory: URL(filePath: "/Users/tester"))
    private let home = URL(filePath: "/Users/tester")

    private func violation(_ path: String, roots: [String] = ["/Users/tester"]) -> String? {
        policy.violation(forItemAt: URL(filePath: path), allowedRoots: roots.map { URL(filePath: $0) })
    }

    @Test("macOS system locations are always protected", arguments: [
        "/System/Library/CoreServices/Finder.app",
        "/usr/local/bin/tool",
        "/bin/zsh",
        "/private/var/db/receipts",
        "/tmp/scratch.txt",
        "/private/tmp/scratch.txt",
        "/var/log/system.log",
        "/etc/hosts",
    ])
    func systemPathsProtected(path: String) {
        #expect(violation(path, roots: ["/"]) != nil)
    }

    @Test("Essential folders themselves are protected", arguments: [
        "/", "/Applications", "/Library", "/Users", "/Users/tester",
        "/Users/tester/Documents", "/Users/tester/Desktop", "/Users/tester/Downloads", "/Users/tester/Library",
    ])
    func essentialFoldersProtected(path: String) {
        #expect(violation(path, roots: ["/"]) != nil)
    }

    @Test("Items inside the user's folders are allowed when access was granted")
    func allowedInsideGrantedFolder() {
        #expect(violation("/Users/tester/Documents/report.pdf") == nil)
        #expect(violation("/Users/tester/Library/Caches/com.example.app") == nil)
        #expect(violation("/Users/tester/Projects/app/build") == nil)
    }

    @Test("Scan location roots, items outside granted folders, and Trash contents are refused")
    func otherRefusals() {
        #expect(violation("/Users/tester/Projects", roots: ["/Users/tester/Projects"])?.contains("scan locations") == true)
        #expect(violation("/Users/other/file.txt")?.contains("outside") == true)
        #expect(violation("/Users/tester/Projects2/a", roots: ["/Users/tester/Projects"])?.contains("outside") == true)
        #expect(violation("/Users/tester/.Trash/old.txt")?.contains("already in the Trash") == true)
        #expect(violation("/Users/tester/file.txt", roots: []) != nil)
    }

    @Test("A symbolic link is judged by its own location, never its destination")
    func symlinkNotResolved() throws {
        let tmp = try TemporaryDirectory()
        let link = tmp.path("link-to-system")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(filePath: "/System"))

        let normalized = PathNormalizer.normalizedPath(link)
        #expect(normalized.hasSuffix("/link-to-system"))

        let localPolicy = PathSafetyPolicy(homeDirectory: tmp.path("home"))
        #expect(localPolicy.violation(forItemAt: link, allowedRoots: [tmp.url]) == nil)
    }
}

@Suite("FileIdentityValidator")
struct FileIdentityValidatorTests {
    private let validator = FileIdentityValidator()

    @Test("An untouched file is unchanged")
    func unchanged() throws {
        let tmp = try TemporaryDirectory()
        let file = try tmp.makeFile("a.txt", size: 100)
        #expect(validator.check(try selectedItem(at: file).identity) == .unchanged)
    }

    @Test("A deleted file is missing")
    func missing() throws {
        let tmp = try TemporaryDirectory()
        let file = try tmp.makeFile("a.txt", size: 100)
        let identity = try selectedItem(at: file).identity
        try FileManager.default.removeItem(at: file)
        #expect(validator.check(identity) == .missing)
    }

    @Test("A file whose size changed is reported as changed")
    func sizeChanged() throws {
        let tmp = try TemporaryDirectory()
        let file = try tmp.makeFile("a.txt", size: 100)
        let identity = try selectedItem(at: file).identity
        try Data(count: 200).write(to: file)
        guard case .changed = validator.check(identity) else {
            Issue.record("Expected changed")
            return
        }
    }

    @Test("A file modified without a size change is reported as changed")
    func dateChanged() throws {
        let tmp = try TemporaryDirectory()
        let file = try tmp.makeFile("a.txt", size: 100, modified: Date(timeIntervalSince1970: 1_000_000))
        let identity = try selectedItem(at: file).identity
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: file.path)
        guard case .changed = validator.check(identity) else {
            Issue.record("Expected changed")
            return
        }
    }

    @Test("A different file with the same name, size and date is detected by its file ID")
    func replacedSameName() throws {
        let tmp = try TemporaryDirectory()
        let date = Date(timeIntervalSince1970: 1_000_000)
        let file = try tmp.makeFile("a.txt", size: 100, modified: date)
        let identity = try selectedItem(at: file).identity
        #expect(identity.fileIdentifier != nil)

        // Create the replacement first so it can't reuse the original's inode.
        let replacement = try tmp.makeFile("replacement.txt", size: 100, modified: date)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: replacement, to: file)

        #expect(validator.check(identity) == .changed("It was replaced by a different item with the same name."))
    }

    @Test("A file replaced by a folder is reported as changed")
    func kindChanged() throws {
        let tmp = try TemporaryDirectory()
        let file = try tmp.makeFile("thing", size: 10)
        let identity = try selectedItem(at: file).identity
        try FileManager.default.removeItem(at: file)
        try tmp.makeDirectory("thing")
        #expect(validator.check(identity) == .changed("It was replaced by a different kind of item."))
    }

    @Test("A folder whose contents changed is still the same folder")
    func folderContentsChange() throws {
        let tmp = try TemporaryDirectory()
        let folder = try tmp.makeDirectory("folder")
        let identity = try selectedItem(at: folder).identity
        try tmp.makeFile("folder/new.txt", size: 10)
        #expect(validator.check(identity) == .unchanged)
    }
}

@Suite("SafeCleanupEngine")
struct SafeCleanupEngineTests {
    private struct Fixture {
        let tmp: TemporaryDirectory
        let root: URL
        let trash: URL
        let history = InMemoryHistory()

        init() throws {
            tmp = try TemporaryDirectory()
            root = try tmp.makeDirectory("root")
            trash = tmp.path("FakeTrash")
        }

        func engine(failing: Set<String> = []) -> SafeCleanupEngine {
            SafeCleanupEngine(
                trash: FakeTrash(trashDirectory: trash, failingNames: failing),
                policy: PathSafetyPolicy(homeDirectory: tmp.path("home"), protectedPrefixes: []),
                history: history,
                access: FixedLocationAccess(root: root)
            )
        }
    }

    @Test("Valid items are moved to the Trash and recorded in history")
    func trashesValidItems() async throws {
        let fixture = try Fixture()
        let file = try fixture.tmp.makeFile("root/a.bin", size: 1_000)
        let folder = try fixture.tmp.makeDirectory("root/folder")
        try fixture.tmp.makeFile("root/folder/inner.bin", size: 500)

        let plan = CleanupPlan(selection: [try selectedItem(at: file), try selectedItem(at: folder)], source: .fileBrowser)
        let report = await fixture.engine().execute(plan, progress: { _ in })

        #expect(report.trashed.count == 2)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(report.trashLocations.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        let records = await fixture.history.records
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.status == .trashed && $0.trashPath != nil && $0.source == .fileBrowser })
    }

    @Test("Changed, missing, protected and failing items aren't moved, and each is recorded")
    func skipsUnsafeItems() async throws {
        let fixture = try Fixture()
        let changed = try fixture.tmp.makeFile("root/changed.bin", size: 100)
        let missing = try fixture.tmp.makeFile("root/missing.bin", size: 100)
        let outside = try fixture.tmp.makeFile("outside.bin", size: 100)
        let failing = try fixture.tmp.makeFile("root/failing.bin", size: 100)
        let good = try fixture.tmp.makeFile("root/good.bin", size: 100)

        let items = try [changed, missing, outside, failing, good].map(selectedItem(at:))
        try Data(count: 999).write(to: changed)
        try FileManager.default.removeItem(at: missing)

        let plan = CleanupPlan(selection: items, source: .storageAnalyzer)
        let report = await fixture.engine(failing: ["failing.bin"]).execute(plan, progress: { _ in })

        func status(_ url: URL) -> CleanupItemResult.Status? {
            report.results.first { $0.item.path == url.path }?.status
        }
        #expect(report.trashed.map(\.item.path) == [good.path])
        if case .skipped(let reason)? = status(changed) { #expect(reason.contains("size")) } else { Issue.record("changed not skipped") }
        if case .skipped(let reason)? = status(missing) { #expect(reason.contains("no longer exists")) } else { Issue.record("missing not skipped") }
        if case .skipped(let reason)? = status(outside) { #expect(reason.contains("outside")) } else { Issue.record("outside not skipped") }
        if case .failed? = status(failing) {} else { Issue.record("failing not failed") }

        #expect(FileManager.default.fileExists(atPath: changed.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: failing.path))
        #expect(await fixture.history.records.count == 5)
    }

    @Test("A scan location's root folder is never moved")
    func refusesLocationRoot() async throws {
        let fixture = try Fixture()
        let plan = CleanupPlan(selection: [try selectedItem(at: fixture.root)], source: .fileBrowser)
        let report = await fixture.engine().execute(plan, progress: { _ in })
        #expect(report.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.root.path))
    }

    @Test("Cancelling stops before the remaining items")
    func cancellation() async throws {
        let fixture = try Fixture()
        let files = try (0..<3).map { try fixture.tmp.makeFile("root/f\($0).bin", size: 10) }
        let plan = CleanupPlan(selection: try files.map(selectedItem(at:)), source: .fileBrowser)
        let engine = fixture.engine()

        let task = Task {
            await engine.execute(plan) { progress in
                if progress.completed == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let report = await task.value

        #expect(report.trashed.count == 1)
        #expect(report.notTrashed.count == 2)
        #expect(report.notTrashed.allSatisfy { $0.message?.contains("Cancelled") == true })
    }

    @Test("A history failure is reported without undoing the cleanup")
    func historyFailure() async throws {
        let fixture = try Fixture()
        await fixture.history.setShouldFail(true)
        let file = try fixture.tmp.makeFile("root/a.bin", size: 10)

        let report = await fixture.engine().execute(CleanupPlan(selection: [try selectedItem(at: file)], source: .fileBrowser), progress: { _ in })

        #expect(report.trashed.count == 1)
        #expect(report.historyWarning != nil)
    }
}

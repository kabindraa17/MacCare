import FileProvider
import Foundation
import Testing
@testable import MacCare

/// Reports chosen files as cloud files, and records removed downloads. Removed files stop being
/// downloaded, as they do in iCloud.
private final class FakeCloud: CloudStatusReading, CloudDownloadRemoving, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: CloudFileState]
    private(set) var removed: [String] = []
    var error: (any Error)?

    init(_ states: [String: CloudFileState]) {
        self.states = states
    }

    func setState(_ state: CloudFileState?, for path: String) {
        lock.withLock { states[path] = state }
    }

    func snapshot(of url: URL) -> CloudFileSnapshot? {
        guard let state = lock.withLock({ states[url.path] }),
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        return CloudFileSnapshot(state: state, modificationDate: values.contentModificationDate, fileSize: values.fileSize.map(Int64.init))
    }

    func removeDownload(of url: URL) throws {
        if let error { throw error }
        lock.withLock {
            removed.append(url.path)
            states[url.path] = nil
        }
    }
}

private func scan(_ root: URL) async throws -> ScanResult {
    try await FileSystemScanner().scan(root: root, options: ScanOptions(), progress: { _ in })
}

private let megabyte = 1_000_000

// MARK: - Reading iCloud status

@Suite("iCloud status")
struct CloudStatusTests {
    @Test func decidesWhereAFileStands() {
        #expect(CloudStatusReader.state(isUploaded: true, isUploading: false, hasConflicts: false, uploadError: nil) == .inCloud)
        #expect(CloudStatusReader.state(isUploaded: true, isUploading: true, hasConflicts: false, uploadError: nil) == .uploading, "Changes waiting to upload")
        #expect(CloudStatusReader.state(isUploaded: true, isUploading: false, hasConflicts: true, uploadError: nil) == .conflict)
        #expect(CloudStatusReader.state(isUploaded: false, isUploading: false, hasConflicts: false, uploadError: nil) == .notUploaded(reason: nil))
    }

    @Test func explainsWhyAFileIsntUploading() {
        let quota = NSError(domain: NSFileProviderErrorDomain, code: NSFileProviderError.Code.insufficientQuota.rawValue)
        #expect(CloudStatusReader.state(isUploaded: false, isUploading: false, hasConflicts: false, uploadError: quota) == .notUploaded(reason: "Your iCloud storage is full"))
        let signedOut = NSError(domain: NSFileProviderErrorDomain, code: NSFileProviderError.Code.notAuthenticated.rawValue)
        #expect(CloudStatusReader.reason(signedOut) == "You're not signed in to iCloud")
        let other = NSError(domain: "Other", code: 1, userInfo: [NSLocalizedDescriptionKey: "Something else"])
        #expect(CloudStatusReader.reason(other) == "Something else")
    }

    @Test func aFileThatIsntInTheCloudHasNoStatus() throws {
        let tmp = try TemporaryDirectory()
        let file = try tmp.makeFile("local.bin", size: 1_000)
        #expect(CloudStatusReader().snapshot(of: file) == nil)
    }

    @Test func onlyFullyUploadedFilesCanLoseTheirDownloads() {
        #expect(CloudFileState.inCloud.canRemoveDownload)
        #expect(!CloudFileState.uploading.canRemoveDownload)
        #expect(!CloudFileState.notUploaded(reason: nil).canRemoveDownload)
        #expect(!CloudFileState.conflict.canRemoveDownload)
    }
}

// MARK: - Finding cloud files in a scan

@Suite("iCloud files in a scan")
struct CloudReportTests {
    @Test func listsLargeDownloadedCloudFiles() async throws {
        let tmp = try TemporaryDirectory()
        let movie = try tmp.makeFile("iCloud/Movie.mov", size: 3 * megabyte)
        let recording = try tmp.makeFile("iCloud/Recording.wav", size: 2 * megabyte)
        let small = try tmp.makeFile("iCloud/Note.txt", size: 1_000)
        _ = try tmp.makeFile("Local/Big.zip", size: 4 * megabyte)
        let cloud = FakeCloud([
            movie.path: .inCloud,
            recording.path: .notUploaded(reason: "Your iCloud storage is full"),
            small.path: .inCloud,
        ])
        let index = try await ScanFileIndex.build(from: try await scan(tmp.url))
        let report = try await CloudFilesReport.build(index: index, minimumSize: Int64(megabyte), reader: cloud)

        #expect(report.files.map(\.name) == ["Movie.mov", "Recording.wav"], "Largest first; small and local files left out")
        #expect(report.checkedCount == 3, "Only files over the minimum are checked")
        #expect(report.removable.map(\.name) == ["Movie.mov"])
        #expect(report.removableBytes >= Int64(3 * megabyte))
        #expect(report.notUploaded.map(\.name) == ["Recording.wav"])
        #expect(report.notUploadedReasons == ["Your iCloud storage is full"])
        #expect(report.files.first?.folderPath.hasSuffix("/iCloud") == true)
    }
}

// MARK: - Removing downloads

@Suite("Removing iCloud downloads")
struct CloudRemovalTests {
    private func setUp(_ state: CloudFileState = .inCloud) async throws -> (TemporaryDirectory, FakeCloud, CloudFile) {
        let tmp = try TemporaryDirectory()
        let url = try tmp.makeFile("iCloud/Movie.mov", size: 2 * megabyte)
        let cloud = FakeCloud([url.path: state])
        let index = try await ScanFileIndex.build(from: try await scan(tmp.url))
        let report = try await CloudFilesReport.build(index: index, minimumSize: Int64(megabyte), reader: cloud)
        return (tmp, cloud, try #require(report.files.first))
    }

    private func remove(_ file: CloudFile, _ cloud: FakeCloud, roots: [URL], protected: [String] = []) async -> CloudRemovalResult.Outcome? {
        await CloudDownloadEngine(reader: cloud, remover: cloud)
            .removeDownloads(of: [file], allowedRoots: roots, userProtected: protected).first?.outcome
    }

    @Test func removesTheDownloadOfAFileSafelyInICloud() async throws {
        let (tmp, cloud, file) = try await setUp()
        #expect(await remove(file, cloud, roots: [tmp.url]) == .removed)
        #expect(cloud.removed == [file.path])
    }

    @Test func leavesFilesOutsideGrantedFolders() async throws {
        let (_, cloud, file) = try await setUp()
        let outcome = await remove(file, cloud, roots: [URL(filePath: "/nowhere")])
        #expect(outcome == .skipped("It isn't in a folder you gave MacCare access to."))
        #expect(cloud.removed.isEmpty)
    }

    @Test func leavesFilesInProtectedFolders() async throws {
        let (tmp, cloud, file) = try await setUp()
        let outcome = await remove(file, cloud, roots: [tmp.url], protected: [tmp.path("iCloud").path])
        #expect(outcome == .skipped("It's in a folder you protected in Settings."))
        #expect(cloud.removed.isEmpty)
    }

    @Test func checksTheFileAgainRightBefore() async throws {
        let (tmp, cloud, file) = try await setUp()
        // Since it was listed, a change started uploading.
        cloud.setState(.uploading, for: file.path)
        #expect(await remove(file, cloud, roots: [tmp.url]) == .skipped(CloudFileState.uploading.explanation))
        // Or it's no longer downloaded.
        cloud.setState(nil, for: file.path)
        #expect(await remove(file, cloud, roots: [tmp.url]) == .skipped("It's no longer downloaded, or no longer in iCloud."))
        #expect(cloud.removed.isEmpty)
    }

    @Test func leavesAFileThatChangedSinceItWasListed() async throws {
        let (tmp, cloud, file) = try await setUp()
        try Data(repeating: 1, count: 3 * megabyte).write(to: file.url)
        let outcome = await remove(file, cloud, roots: [tmp.url])
        #expect(outcome == .skipped("It changed since MacCare checked it. Check again to see it as it is now."))
        #expect(cloud.removed.isEmpty)
    }

    @Test func reportsWhenMacOSDoesntAllowIt() async throws {
        let (tmp, cloud, file) = try await setUp()
        cloud.error = CocoaError(.fileWriteNoPermission)
        #expect(await remove(file, cloud, roots: [tmp.url]) == .notAllowed)
        cloud.error = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
            NSLocalizedDescriptionKey: "The file couldn’t be saved.",
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)),
        ])
        #expect(await remove(file, cloud, roots: [tmp.url]) == .notAllowed, "A permission error underneath counts too")
        cloud.error = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSLocalizedDescriptionKey: "The file couldn’t be saved."])
        #expect(await remove(file, cloud, roots: [tmp.url]) == .failed("The file couldn’t be saved."))
    }
}

// MARK: - The screen

@Suite("iCloud Downloads screen")
@MainActor
struct CloudDownloadsModelTests {
    private func setUp() async throws -> (TemporaryDirectory, FakeCloud, CloudDownloadsViewModel, ScanResult) {
        let tmp = try TemporaryDirectory()
        let movie = try tmp.makeFile("iCloud/Movie.mov", size: 3 * megabyte)
        let song = try tmp.makeFile("iCloud/Song.m4a", size: 2 * megabyte)
        let recording = try tmp.makeFile("iCloud/Recording.wav", size: 2 * megabyte)
        let cloud = FakeCloud([movie.path: .inCloud, song.path: .inCloud, recording.path: .notUploaded(reason: "Your iCloud storage is full")])
        let model = CloudDownloadsViewModel(reader: cloud, remover: cloud, actions: RecordingFileActions())
        model.minimumSize = Int64(megabyte)
        model.grantedRoots = { [tmp.url] }
        let result = try await scan(tmp.url)
        await model.refresh(for: result)
        return (tmp, cloud, model, result)
    }

    @Test func showsFilesSafelyInICloudFirst() async throws {
        let (tmp, _, model, result) = try await setUp()
        defer { withExtendedLifetime(tmp) {} }
        #expect(model.report(for: result) != nil)
        #expect(model.visibleFiles.map(\.name) == ["Movie.mov", "Song.m4a"])
        model.filter = .notInCloud
        #expect(model.visibleFiles.map(\.name) == ["Recording.wav"])
        model.filter = .all
        #expect(model.visibleFiles.count == 3)
        model.minimumSize = 100 * Int64(megabyte)
        #expect(model.report(for: result) == nil, "A report for another minimum size isn't shown")
    }

    @Test func onlyFilesSafelyInICloudCanBeChecked() async throws {
        let (tmp, _, model, _) = try await setUp()
        defer { withExtendedLifetime(tmp) {} }
        model.filter = .all
        model.checkAll(model.visibleFiles)
        #expect(model.checkedFiles.map(\.name).sorted() == ["Movie.mov", "Song.m4a"])
        let recording = try #require(model.visibleFiles.first { $0.name == "Recording.wav" })
        model.setChecked(recording, true)
        #expect(!model.isChecked(recording))
        model.reviewRemoval(model.visibleFiles)
        guard case .reviewing(let files) = model.removalStage else { Issue.record("No review"); return }
        #expect(files.map(\.name).sorted() == ["Movie.mov", "Song.m4a"])
    }

    @Test func removesDownloadsAfterYouConfirm() async throws {
        let (tmp, cloud, model, _) = try await setUp()
        defer { withExtendedLifetime(tmp) {} }
        model.checkAll(model.visibleFiles)
        model.reviewRemoval(model.checkedFiles)
        #expect(cloud.removed.isEmpty, "Nothing happens until you confirm")

        model.confirmRemoval()
        #expect(model.isRemoving)
        await model.waitForRemoval()
        guard case .finished(let results) = model.removalStage else { Issue.record("Not finished"); return }
        #expect(results.allSatisfy { $0.isRemoved })
        #expect(cloud.removed.count == 2)
        #expect(model.visibleFiles.isEmpty, "Removed files leave the list")
        #expect(model.checkedFiles.isEmpty)
        model.dismissRemoval()
        #expect(model.removalStage == nil)
    }

    @Test func filesMovedToTheTrashLeaveTheList() async throws {
        let (tmp, _, model, _) = try await setUp()
        defer { withExtendedLifetime(tmp) {} }
        model.checkAll(model.visibleFiles)
        model.itemsWereRemoved([tmp.path("iCloud").path])
        #expect(model.visibleFiles.isEmpty)
        #expect(model.checkedFiles.isEmpty)
    }

    @Test func aNewScanForgetsTheResults() async throws {
        let (tmp, _, model, result) = try await setUp()
        defer { withExtendedLifetime(tmp) {} }
        model.checkAll(model.visibleFiles)
        model.reset()
        #expect(model.report(for: result) == nil)
        #expect(model.checkedFiles.isEmpty)
    }
}

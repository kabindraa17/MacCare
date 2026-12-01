import Foundation
@testable import MacCare

/// Grants a fixed set of folders, standing in for the bookmark-backed registry.
actor FixedLocationAccess: LocationAccessProviding {
    private let roots: [URL]

    init(root: URL) { roots = [root] }
    init(roots: [URL]) { self.roots = roots }

    func rootURL(for location: ScanLocation) -> URL { roots[0] }
    func activeRoots() -> [URL] { roots }
    func revokeAccess(to locationID: UUID) {}
}

/// Moves items into a scratch folder instead of the real Trash, so tests never touch the user's Trash.
struct FakeTrash: TrashOperation {
    let trashDirectory: URL
    /// Item names that fail to move, to simulate errors.
    var failingNames: Set<String> = []

    func moveToTrash(_ url: URL) throws -> URL? {
        if failingNames.contains(url.lastPathComponent) {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        try FileManager.default.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
        let destination = trashDirectory.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

actor InMemoryHistory: CleanupHistoryRepository {
    private(set) var records: [CleanupRecord] = []
    var shouldFail = false

    func setShouldFail(_ value: Bool) { shouldFail = value }

    func loadAll() -> [CleanupRecord] { records }

    func append(_ newRecords: [CleanupRecord]) throws {
        if shouldFail { throw MacCareError.persistenceFailed(reason: "Simulated failure") }
        records.insert(contentsOf: newRecords, at: 0)
    }

    func markRestored(_ ids: Set<UUID>, on date: Date) {
        for index in records.indices where ids.contains(records[index].id) {
            records[index].restoredDate = date
        }
    }

    func removeRecords(before date: Date) -> Int {
        let count = records.count
        records.removeAll { $0.date < date }
        return count - records.count
    }

    func removeAll() {
        records.removeAll()
    }
}

@MainActor
final class RecordingFileActions: FileActionsPerforming {
    var opened: [URL] = []
    var revealed: [[URL]] = []
    var copied: [[URL]] = []
    var openResult = true

    func open(_ url: URL) -> Bool {
        opened.append(url)
        return openResult
    }

    func revealInFinder(_ urls: [URL]) { revealed.append(urls) }
    func openContainingFolder(_ url: URL) -> Bool { openResult }
    func copyPaths(_ urls: [URL]) { copied.append(urls) }
}

/// Builds a `SelectedItem` from what's on disk right now, as the File Browser would.
func selectedItem(at url: URL) throws -> SelectedItem {
    let values = try url.resourceValues(forKeys: Set(FileSystemBrowser.resourceKeys))
    let item = FileSystemBrowser.makeItem(url: url, values: values)
    return SelectedItem(item: item, measuredFolderSize: item.isContainer ? 0 : nil)
}

/// Reports a fixed set of running apps.
@MainActor
final class FakeRunningApplications: RunningApplicationsProviding {
    var apps: [String: String]

    init(_ apps: [String: String] = [:]) { self.apps = apps }

    func runningApplications() -> [String: String] { apps }
}

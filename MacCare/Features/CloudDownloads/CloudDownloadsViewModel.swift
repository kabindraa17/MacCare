import Foundation
import Observation

/// Downloaded files that are safely stored in iCloud, whose downloads can be removed to free space,
/// and files that aren't in iCloud yet. Works from the latest scan.
@Observable
@MainActor
final class CloudDownloadsViewModel {
    enum Filter: String, CaseIterable, Identifiable {
        case inCloud
        case notInCloud
        case all

        var id: String { rawValue }

        var title: String {
            switch self {
            case .inCloud: "Safely in iCloud"
            case .notInCloud: "Not in iCloud Yet"
            case .all: "All Downloaded"
            }
        }
    }

    enum RemovalStage: Equatable {
        case reviewing([CloudFile])
        case running(done: Int, total: Int)
        case finished([CloudRemovalResult])
    }

    struct RefreshKey: Hashable {
        let resultID: UUID
        let root: ObjectIdentifier
        let minimumSize: Int64
    }

    static let minimumSizes: [Int64] = [1_000_000, 10_000_000, 100_000_000, 1_000_000_000]

    var minimumSize: Int64 = 10_000_000
    var filter: Filter = .inCloud
    var sortOrder: [KeyPathComparator<CloudFile>] = [KeyPathComparator(\CloudFile.allocatedSize, order: .reverse)]
    var tableSelection: Set<CloudFile.ID> = []
    /// Files checked for removing their downloads.
    private(set) var checked: Set<CloudFile.ID> = []
    private(set) var report: CloudFilesReport?
    /// Files checked so far, while checking.
    private(set) var progress: (done: Int, total: Int)?
    private(set) var failureMessage: String?
    var removalStage: RemovalStage?

    /// Opens access to every granted folder and returns their URLs.
    @ObservationIgnored var grantedRoots: () async -> [URL] = { [] }
    @ObservationIgnored var protectedFolders: () -> [String] = { [] }
    /// Reports when removing ends, for VoiceOver.
    @ObservationIgnored var announce: (String) -> Void = { _ in }

    private let reader: any CloudStatusReading
    private let engine: CloudDownloadEngine
    private let actions: any FileActionsPerforming
    @ObservationIgnored private var index: ScanFileIndex?
    @ObservationIgnored private var removalTask: Task<Void, Never>?

    init(reader: any CloudStatusReading, remover: any CloudDownloadRemoving, actions: any FileActionsPerforming) {
        self.reader = reader
        engine = CloudDownloadEngine(reader: reader, remover: remover)
        self.actions = actions
    }

    // MARK: - Checking

    func refreshKey(for result: ScanResult) -> RefreshKey {
        RefreshKey(resultID: result.id, root: ObjectIdentifier(result.root), minimumSize: minimumSize)
    }

    /// The report, if it was built from `result`. A report from an earlier scan is never shown.
    func report(for result: ScanResult) -> CloudFilesReport? {
        guard let report, report.resultID == result.id, report.minimumSize == minimumSize else { return nil }
        return report
    }

    /// Checks the iCloud status of the scan's files. Cancelling the calling task keeps the previous report.
    func refresh(for result: ScanResult) async {
        failureMessage = nil
        if report?.resultID != result.id {
            report = nil
            checked = []
            tableSelection = []
        }
        progress = (0, 0)
        defer { progress = nil }
        do {
            _ = await grantedRoots()
            let index: ScanFileIndex
            if let cached = self.index, cached.isCurrent(for: result) {
                index = cached
            } else {
                index = try await ScanFileIndex.build(from: result)
                self.index = index
            }
            let report = try await CloudFilesReport.build(index: index, minimumSize: minimumSize, reader: reader) { done, total in
                Task { @MainActor [weak self] in
                    if self?.progress != nil { self?.progress = (done, total) }
                }
            }
            guard !Task.isCancelled else { return }
            self.report = report
            let ids = Set(report.removable.map(\.id))
            checked.formIntersection(ids)
            tableSelection.formIntersection(Set(report.files.map(\.id)))
        } catch is CancellationError {
            // A newer check started, or the view went away.
        } catch {
            failureMessage = error.localizedDescription
        }
    }

    /// Forgets the results, as when a new scan starts.
    func reset() {
        report = nil
        index = nil
        checked = []
        tableSelection = []
    }

    // MARK: - Lists

    /// The files to show, in the chosen order.
    var visibleFiles: [CloudFile] {
        guard let report else { return [] }
        let files = switch filter {
        case .inCloud: report.files.filter(\.state.canRemoveDownload)
        case .notInCloud: report.files.filter { !$0.state.canRemoveDownload }
        case .all: report.files
        }
        return files.sorted(using: sortOrder)
    }

    // MARK: - Checking files

    func isChecked(_ file: CloudFile) -> Bool { checked.contains(file.id) }

    func setChecked(_ file: CloudFile, _ isOn: Bool) {
        guard file.state.canRemoveDownload else { return }
        if isOn { checked.insert(file.id) } else { checked.remove(file.id) }
    }

    func checkAll(_ files: [CloudFile]) {
        checked.formUnion(files.filter(\.state.canRemoveDownload).map(\.id))
    }

    func uncheckAll() {
        checked = []
    }

    var checkedFiles: [CloudFile] {
        report?.files.filter { checked.contains($0.id) } ?? []
    }

    var checkedBytes: Int64 { checkedFiles.reduce(0) { $0 + $1.allocatedSize } }

    // MARK: - Removing downloads

    /// Starts the review. Nothing is removed until `confirmRemoval` is called.
    func reviewRemoval(_ files: [CloudFile]) {
        let removable = files.filter(\.state.canRemoveDownload)
        guard !removable.isEmpty, removalTask == nil else { return }
        removalStage = .reviewing(removable)
    }

    func confirmRemoval() {
        guard case .reviewing(let files) = removalStage else { return }
        removalStage = .running(done: 0, total: files.count)
        let engine = engine
        removalTask = Task { [weak self] in
            guard let self else { return }
            let roots = await self.grantedRoots()
            let results = await engine.removeDownloads(of: files, allowedRoots: roots, userProtected: self.protectedFolders()) { done in
                Task { @MainActor [weak self] in
                    if case .running(_, let total) = self?.removalStage { self?.removalStage = .running(done: done, total: total) }
                }
            }
            self.finishRemoval(results)
        }
    }

    private func finishRemoval(_ results: [CloudRemovalResult]) {
        removalTask = nil
        let removed = Set(results.filter(\.isRemoved).map(\.file.id))
        report?.files.removeAll { removed.contains($0.id) }
        checked.subtract(removed)
        tableSelection.subtract(removed)
        removalStage = .finished(results)
        announce("Removed \(removed.count.formatted()) of \(results.count.formatted()) \(results.count == 1 ? "download" : "downloads").")
    }

    /// Waits for removing to finish. Used by tests.
    func waitForRemoval() async {
        await removalTask?.value
    }

    var isRemoving: Bool { removalTask != nil }

    func cancelRemoval() {
        removalTask?.cancel()
    }

    func dismissRemoval() {
        guard removalTask == nil else { return }
        removalStage = nil
    }

    // MARK: - Finder

    func showInFinder(_ files: [CloudFile]) {
        actions.revealInFinder(Array(files.prefix(100).map(\.url)))
    }

    /// Updates the list after items moved to the Trash, whichever feature moved them.
    func itemsWereRemoved(_ paths: [String]) {
        let removed = Set(paths)
        guard !removed.isEmpty else { return }
        report?.files.removeAll { PathNormalizer.isAtOrInside($0.path, anyOf: removed) }
        checked = checked.filter { !PathNormalizer.isAtOrInside($0, anyOf: removed) }
    }
}

import Foundation
import Observation

/// Storage health for the startup disk, and problems found in the latest scan.
@Observable
@MainActor
final class DiagnosticsViewModel {
    typealias Item = DiagnosticsReport.Item

    struct RefreshKey: Hashable {
        let resultID: UUID
        let root: ObjectIdentifier
    }

    private(set) var volume: DashboardViewModel.VolumeState = .loading
    private(set) var report: DiagnosticsReport?
    private(set) var isWorking = false
    private(set) var failureMessage: String?
    /// Highlighted rows, for Quick Look and context menus. Checked items live in the selection model.
    var tableSelection: Set<Item.ID> = []

    private let volumeInfo: any VolumeInfoProviding
    private let homeDirectory: URL
    private let linkChecker: LinkChecker
    @ObservationIgnored private var itemsByPath: [String: Item] = [:]

    init(volumeInfo: any VolumeInfoProviding, homeDirectory: URL, linkChecker: LinkChecker = .fileSystem) {
        self.volumeInfo = volumeInfo
        self.homeDirectory = homeDirectory
        self.linkChecker = linkChecker
    }

    var storageHealth: StorageHealth? {
        if case .loaded(let info) = volume { return StorageHealth.evaluate(info) }
        return nil
    }

    func refreshVolume() {
        do {
            volume = .loaded(try volumeInfo.volumeInfo(for: SystemPaths.startupVolume))
        } catch {
            volume = .failed(error.localizedDescription)
        }
    }

    func refreshKey(for result: ScanResult) -> RefreshKey {
        RefreshKey(resultID: result.id, root: ObjectIdentifier(result.root))
    }

    func refresh(for result: ScanResult, now: Date = Date()) async {
        isWorking = true
        failureMessage = nil
        if report?.resultID != result.id {
            report = nil
            itemsByPath = [:]
            tableSelection = []
        }
        do {
            let report = try await DiagnosticsReport.build(result: result, homeDirectory: homeDirectory, now: now, linkChecker: linkChecker)
            guard !Task.isCancelled else { return }
            self.report = report
            itemsByPath = Dictionary(report.items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            tableSelection.formIntersection(itemsByPath.keys)
            isWorking = false
        } catch is CancellationError {
            // A newer refresh has started, or the view went away.
        } catch {
            failureMessage = error.localizedDescription
            isWorking = false
        }
    }

    /// The report, if it was built from `result`. A report from an earlier scan is never shown.
    func report(for result: ScanResult) -> DiagnosticsReport? {
        report?.resultID == result.id ? report : nil
    }

    func item(atPath path: String) -> Item? {
        itemsByPath[path]
    }

    /// Notes for the Trash review. Diagnostics explains every item it lists.
    func advice(for selected: [SelectedItem]) -> CleanupAdvice {
        let items = selected.compactMap { itemsByPath[$0.path] }
        var notes: [String] = []
        let recent = items.filter(\.isRecent).count
        if recent > 0 {
            notes.append("\(recent) unfinished download\(recent == 1 ? " was" : "s were") changed in the last day and may still be downloading. Moving \(recent == 1 ? "it" : "them") stops the download.")
        }
        let links = items.filter { $0.node.kind == .symlink }.count
        if links > 0 {
            notes.append("Only the \(links == 1 ? "link" : "links") will be moved. Broken links point to nothing, so no other files are affected.")
        }
        return CleanupAdvice(notes: notes, explainedPaths: Set(items.map(\.path)))
    }
}

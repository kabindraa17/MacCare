import Foundation
import Observation

/// Sorts the Downloads folder from the latest scan into downloads that can probably go:
/// installers for installed apps, unpacked archives, copies, unfinished downloads and old ones.
@Observable
@MainActor
final class DownloadsViewModel {
    typealias Item = DownloadItem

    struct RefreshKey: Hashable {
        let resultID: UUID
        let root: ObjectIdentifier
        let oldAfter: DownloadAge
    }

    var oldAfter: DownloadAge = .sixMonths
    private(set) var report: DownloadsReport?
    private(set) var isWorking = false
    private(set) var failureMessage: String?
    /// Highlighted rows, for Quick Look and context menus. Checked items live in the selection model.
    var tableSelection: Set<Item.ID> = []

    private let inventory: any ApplicationInventorying
    private let usage: any DownloadUsageReading
    private let homeDirectory: URL
    private let applicationFolders: [URL]
    @ObservationIgnored private var itemsByPath: [String: Item] = [:]

    init(
        inventory: any ApplicationInventorying,
        usage: any DownloadUsageReading,
        homeDirectory: URL,
        applicationFolders: [URL]? = nil
    ) {
        self.inventory = inventory
        self.usage = usage
        self.homeDirectory = homeDirectory
        self.applicationFolders = applicationFolders
            ?? [ApplicationsViewModel.applicationsFolder, homeDirectory.appending(path: "Applications", directoryHint: .isDirectory)]
    }

    func refreshKey(for result: ScanResult) -> RefreshKey {
        RefreshKey(resultID: result.id, root: ObjectIdentifier(result.root), oldAfter: oldAfter)
    }

    /// Brings the report up to date for `result`. Installed apps are listed again each time, so
    /// an app installed since the last check is matched.
    func refresh(for result: ScanResult, now: Date = Date()) async {
        isWorking = true
        failureMessage = nil
        if report?.resultID != result.id {
            report = nil
            itemsByPath = [:]
            tableSelection = []
        }
        let apps = await inventory.applications(in: applicationFolders).apps
        do {
            let report = try await DownloadsReport.build(
                result: result, homeDirectory: homeDirectory, apps: apps, usage: usage, oldAfter: oldAfter, now: now
            )
            guard !Task.isCancelled else { return }
            self.report = report
            itemsByPath = Dictionary(report.items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            tableSelection.formIntersection(itemsByPath.keys)
            isWorking = false
        } catch is CancellationError {
            // A newer refresh has started, or the view went away. It owns `isWorking` now.
        } catch {
            failureMessage = error.localizedDescription
            isWorking = false
        }
    }

    /// The report, if it was built from `result`. A report from an earlier scan is never shown.
    func report(for result: ScanResult) -> DownloadsReport? {
        report?.resultID == result.id ? report : nil
    }

    func item(atPath path: String) -> Item? {
        itemsByPath[path]
    }

    /// Notes for the Trash review, and the copies each duplicate must leave behind.
    func advice(for selected: [SelectedItem]) -> CleanupAdvice {
        let items = selected.compactMap { itemsByPath[$0.path] }
        var notes: [String] = []
        func count(_ number: Int, _ singular: String, _ plural: String) -> String {
            "\(number.formatted()) \(number == 1 ? singular : plural)"
        }

        let unmatched = items.filter(\.isUnmatchedInstaller).count
        if unmatched > 0 {
            notes.append("\(count(unmatched, "installer doesn't", "installers don't")) match an installed app. If you haven't installed \(unmatched == 1 ? "it" : "them") yet, you'd need to download \(unmatched == 1 ? "it" : "them") again.")
        }
        let newer = items.filter { $0.finding == .installer && $0.appName != nil && $0.caution != nil }.count
        if newer > 0 {
            notes.append("\(count(newer, "installer is", "installers are")) newer than the installed app and may be \(newer == 1 ? "an update" : "updates") you haven't installed yet.")
        }
        let recent = items.filter { $0.finding == .unfinished && $0.caution != nil }.count
        if recent > 0 {
            notes.append("\(count(recent, "unfinished download was", "unfinished downloads were")) changed in the last day and may still be downloading. Moving \(recent == 1 ? "it" : "them") stops the download.")
        }
        let copies = items.filter { $0.finding == .duplicate }
        if !copies.isEmpty {
            notes.append("\(count(copies.count, "copy has", "copies have")) the same content as another download, which stays. Each is moved only if the one MacCare keeps is still there, unchanged.")
        }
        var required: [String: [FileIdentity]] = [:]
        for copy in copies {
            required[copy.path] = copy.keptCopy.map { [$0] } ?? []
        }
        return CleanupAdvice(notes: notes, requiredCopies: required, explainedPaths: Set(items.map(\.path)))
    }
}

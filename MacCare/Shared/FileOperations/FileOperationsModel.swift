import Foundation
import Observation

/// What a double-click on a file does.
enum DoubleClickAction: String, CaseIterable, Identifiable {
    case quickLook
    case open

    static let storageKey = "fileDoubleClickAction"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quickLook: "Preview with Quick Look"
        case .open: "Open with default app"
        }
    }
}

/// An item shown in the inspector sheet.
struct InspectedFile: Identifiable, Equatable {
    let url: URL
    var id: String { url.path }
}

/// File actions, Quick Look, the inspector, and the Move to Trash flow for one feature.
/// Each feature has its own instance, so each has its own selection.
@Observable
@MainActor
final class FileOperationsModel {
    enum CleanupStage {
        case reviewing(CleanupPlan)
        case running(CleanupPlan, CleanupProgress)
        case finished(CleanupReport)
    }

    let selection = FileSelectionModel()
    let source: CleanupSource

    var quickLookURL: URL?
    private(set) var quickLookItems: [URL] = []
    var inspected: InspectedFile?
    private(set) var cleanupStage: CleanupStage?

    /// Called on the main actor with the paths that were moved to the Trash.
    @ObservationIgnored var onItemsTrashed: (([String]) -> Void)?
    /// Lets a feature attach advice to every plan it reviews, such as notes about running apps or
    /// the copies a duplicate must leave behind.
    @ObservationIgnored var adviser: (([SelectedItem]) -> CleanupAdvice)?
    /// Reports when a cleanup ends, for VoiceOver.
    @ObservationIgnored var announce: (String) -> Void = { _ in }

    private let actions: any FileActionsPerforming
    private let engine: any FileCleaning
    private let metadataReader: any FileMetadataReading
    private let sizer: any FolderSizing
    private let errors: ErrorCenter
    @ObservationIgnored private var cleanupTask: Task<Void, Never>?

    init(
        source: CleanupSource,
        actions: any FileActionsPerforming,
        engine: any FileCleaning,
        metadataReader: any FileMetadataReading,
        sizer: any FolderSizing,
        errors: ErrorCenter
    ) {
        self.source = source
        self.actions = actions
        self.engine = engine
        self.metadataReader = metadataReader
        self.sizer = sizer
        self.errors = errors
    }

    // MARK: - Finder integration

    func open(_ url: URL) {
        if !actions.open(url) {
            errors.present(
                title: "Couldn't Open “\(url.lastPathComponent)”",
                message: "No app could open it, or macOS didn't allow access."
            )
        }
    }

    func revealInFinder(_ urls: [URL]) {
        actions.revealInFinder(urls)
    }

    func openContainingFolder(_ url: URL) {
        if !actions.openContainingFolder(url) {
            errors.present(
                title: "Couldn't Open the Enclosing Folder",
                message: "macOS couldn't open the folder containing “\(url.lastPathComponent)”."
            )
        }
    }

    func copyPaths(_ urls: [URL]) {
        actions.copyPaths(urls)
    }

    // MARK: - Quick Look and inspector

    /// Shows Quick Look for `urls`, starting at `focus`. Calling it again while it's open closes it.
    func toggleQuickLook(_ urls: [URL], focus: URL? = nil) {
        if quickLookURL != nil {
            quickLookURL = nil
            return
        }
        guard let first = focus ?? urls.first else { return }
        quickLookItems = urls.isEmpty ? [first] : urls
        quickLookURL = first
    }

    func showInfo(_ url: URL) {
        inspected = InspectedFile(url: url)
    }

    func metadata(for url: URL) -> Result<FileMetadata, any Error> {
        Result { try metadataReader.metadata(for: url) }
    }

    func folderSize(of url: URL) async throws -> FolderSize {
        try await sizer.size(of: url)
    }

    // MARK: - Move to Trash

    var isCleanupRunning: Bool {
        if case .running = cleanupStage { return true }
        return false
    }

    /// Starts the review step. Nothing is moved until `confirmCleanup` is called.
    func reviewTrash(_ items: [SelectedItem]) {
        guard !items.isEmpty, !isCleanupRunning else { return }
        cleanupStage = .reviewing(CleanupPlan(selection: items, source: source, advice: adviser?(items) ?? .none))
    }

    func reviewSelectionForTrash() {
        reviewTrash(selection.allItems)
    }

    /// Runs the reviewed plan, leaving out any paths the user unchecked in the review.
    func confirmCleanup(excluding excluded: Set<String> = []) {
        guard case .reviewing(let reviewed) = cleanupStage else { return }
        let plan = reviewed.excluding(excluded)
        guard !plan.items.isEmpty else {
            cleanupStage = nil
            return
        }
        cleanupStage = .running(plan, CleanupProgress(completed: 0, total: plan.items.count, currentName: ""))

        let (stream, continuation) = AsyncStream.makeStream(of: CleanupProgress.self, bufferingPolicy: .bufferingNewest(1))
        Task { [weak self] in
            for await progress in stream {
                guard let self, case .running(let running, _) = self.cleanupStage else { continue }
                self.cleanupStage = .running(running, progress)
            }
        }

        let engine = engine
        cleanupTask = Task { [weak self] in
            let report = await engine.execute(plan) { continuation.yield($0) }
            continuation.finish()
            guard let self else { return }
            self.cleanupStage = .finished(report)
            self.announce(Self.announcement(for: report))
            let moved = report.trashedPaths
            if !moved.isEmpty {
                self.selection.deselect(paths: moved)
                self.onItemsTrashed?(moved)
            }
            if let warning = report.historyWarning {
                self.errors.present(title: "Items Moved, but History Wasn't Saved", message: warning)
            }
        }
    }

    static func announcement(for report: CleanupReport) -> String {
        let moved = report.trashed.count
        var text = moved == 0
            ? "Nothing was moved to the Trash."
            : "Moved \(moved.formatted()) \(moved == 1 ? "item" : "items") to the Trash, \(report.trashedBytes.formattedBytes)."
        let notMoved = report.notTrashed.count
        if notMoved > 0 {
            text += " \(notMoved.formatted()) \(notMoved == 1 ? "item wasn't" : "items weren't") moved."
        }
        return text
    }

    /// Stops after the current item. Items already moved stay in the Trash.
    func cancelCleanup() {
        cleanupTask?.cancel()
    }

    func dismissCleanup() {
        guard !isCleanupRunning else { return }
        cleanupStage = nil
    }

    /// Waits for a running cleanup to finish. Used by tests.
    func waitForCleanup() async {
        await cleanupTask?.value
    }
}

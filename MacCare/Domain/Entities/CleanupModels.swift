import Foundation

/// Which part of the app started a cleanup.
enum CleanupSource: String, Codable, Sendable {
    case storageAnalyzer
    case fileBrowser
    case largeOldFiles

    var displayName: String {
        switch self {
        case .storageAnalyzer: "Storage Analyzer"
        case .fileBrowser: "File Browser"
        case .largeOldFiles: "Large & Old Files"
        }
    }
}

/// The items that will be moved to the Trash, after removing items inside other selected folders.
struct CleanupPlan: Sendable {
    let items: [SelectedItem]
    /// Selected items left out because a selected folder already contains them.
    let coveredByParentCount: Int
    let source: CleanupSource

    init(selection: [SelectedItem], source: CleanupSource) {
        let split = SelectionMath.topLevel(selection)
        items = split.kept.sorted { $0.allocatedSize != $1.allocatedSize ? $0.allocatedSize > $1.allocatedSize : $0.path < $1.path }
        coveredByParentCount = split.nested.count
        self.source = source
    }

    private init(items: [SelectedItem], coveredByParentCount: Int, source: CleanupSource) {
        self.items = items
        self.coveredByParentCount = coveredByParentCount
        self.source = source
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.allocatedSize } }
    var containsUnmeasuredFolders: Bool { items.contains { !$0.isSizeKnown } }

    func excluding(_ paths: Set<String>) -> CleanupPlan {
        CleanupPlan(items: items.filter { !paths.contains($0.path) }, coveredByParentCount: coveredByParentCount, source: source)
    }

    /// Advisory notes shown before confirming. These don't block anything; the user decides.
    func warnings(homeDirectory: URL = SystemPaths.realHomeDirectory) -> [String] {
        var notes: [String] = []
        let folders = items.filter { $0.kind == .directory }.count
        if folders > 0 {
            notes.append("\(folders) folder\(folders == 1 ? "" : "s") will be moved with everything inside.")
        }
        let apps = items.filter { $0.kind == .package && $0.category == .applications }.count
        if apps > 0 {
            notes.append("\(apps) application\(apps == 1 ? "" : "s") selected. Their settings and support files stay behind.")
        }
        let libraryPrefix = homeDirectory.appending(path: "Library").path + "/"
        let inLibrary = items.filter { $0.path.hasPrefix(libraryPrefix) }.count
        if inLibrary > 0 {
            notes.append("\(inLibrary) item\(inLibrary == 1 ? " is" : "s are") inside your Library folder, where apps keep their data. Removing \(inLibrary == 1 ? "it" : "them") may reset or break those apps.")
        }
        let hidden = items.filter(\.isHidden).count
        if hidden > 0 {
            notes.append("\(hidden) hidden item\(hidden == 1 ? "" : "s") selected. Hidden files are often used by apps or the system.")
        }
        if containsUnmeasuredFolders {
            notes.append("Some folder sizes haven't been measured yet, so the total may be low.")
        }
        if coveredByParentCount > 0 {
            notes.append("\(coveredByParentCount) selected item\(coveredByParentCount == 1 ? " is" : "s are") inside a selected folder and will move with it.")
        }
        return notes
    }
}

struct CleanupProgress: Sendable, Equatable {
    var completed: Int
    var total: Int
    var currentName: String

    var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }
}

struct CleanupItemResult: Identifiable, Sendable {
    enum Status: Sendable {
        /// Moved to the Trash. The Trash location is included when macOS reports it.
        case trashed(URL?)
        /// Deliberately not moved, for example because it changed since it was selected.
        case skipped(String)
        /// Moving it to the Trash was attempted and failed.
        case failed(String)
    }

    let item: SelectedItem
    let status: Status

    var id: String { item.id }

    var isTrashed: Bool {
        if case .trashed = status { return true }
        return false
    }

    var message: String? {
        switch status {
        case .trashed: nil
        case .skipped(let reason), .failed(let reason): reason
        }
    }
}

struct CleanupReport: Sendable {
    let results: [CleanupItemResult]
    let source: CleanupSource
    /// Set when the operation finished but couldn't be written to the cleanup history.
    let historyWarning: String?

    var trashed: [CleanupItemResult] { results.filter(\.isTrashed) }
    var notTrashed: [CleanupItemResult] { results.filter { !$0.isTrashed } }
    var trashedBytes: Int64 { trashed.reduce(0) { $0 + $1.item.allocatedSize } }
    var trashedPaths: [String] { trashed.map(\.item.path) }
    var trashLocations: [URL] {
        trashed.compactMap {
            if case .trashed(let url) = $0.status { return url }
            return nil
        }
    }
}

/// A persisted entry in the cleanup history.
struct CleanupRecord: Codable, Sendable, Identifiable, Equatable {
    enum Status: String, Codable, Sendable {
        case trashed, skipped, failed
    }

    let id: UUID
    let date: Date
    let name: String
    let originalPath: String
    let trashPath: String?
    let allocatedSize: Int64
    let category: FileCategory
    let kind: FileNode.Kind
    let source: CleanupSource
    let status: Status
    let message: String?

    init(result: CleanupItemResult, source: CleanupSource, date: Date) {
        id = UUID()
        self.date = date
        name = result.item.name
        originalPath = result.item.path
        allocatedSize = result.item.allocatedSize
        category = result.item.category
        kind = result.item.kind
        self.source = source
        message = result.message
        switch result.status {
        case .trashed(let url):
            status = .trashed
            trashPath = url?.path
        case .skipped:
            status = .skipped
            trashPath = nil
        case .failed:
            status = .failed
            trashPath = nil
        }
    }
}

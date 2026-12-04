import Foundation

/// Which part of the app started a cleanup.
enum CleanupSource: String, Codable, Sendable {
    case storageAnalyzer
    case fileBrowser
    case largeOldFiles
    case duplicates
    case junkCleaner
    case developerCleanup
    case applications
    case diagnostics
    case smartCare
    case similarPhotos
    case securityCheck
    case downloads

    var displayName: String {
        switch self {
        case .storageAnalyzer: "Storage Analyzer"
        case .fileBrowser: "File Browser"
        case .largeOldFiles: "Large & Old Files"
        case .duplicates: "Duplicate Finder"
        case .junkCleaner: "Smart Junk Cleaner"
        case .developerCleanup: "Developer Cleanup"
        case .applications: "Applications"
        case .diagnostics: "System Diagnostics"
        case .smartCare: "Smart Care"
        case .similarPhotos: "Similar Photos"
        case .securityCheck: "Security Check"
        case .downloads: "Downloads"
        }
    }
}

/// Extra information a feature attaches to a cleanup plan.
struct CleanupAdvice: Sendable {
    /// Notes shown in the review before the general warnings.
    var notes: [String] = []
    /// For an item that has other copies of the same content: those copies. The item is moved only
    /// if at least one of them still exists, unchanged, at that moment, so the last copy of a file is
    /// never removed. An empty list means no copy would be left, so the item is always kept.
    var requiredCopies: [String: [FileIdentity]] = [:]
    /// Items a cleanup rule explains, such as app caches. The general warnings about the Library
    /// folder and hidden items leave these out, because the feature already explained them.
    var explainedPaths: Set<String> = []

    static let none = CleanupAdvice()
}

/// The items that will be moved to the Trash, after removing items inside other selected folders.
struct CleanupPlan: Sendable {
    let items: [SelectedItem]
    /// Selected items left out because a selected folder already contains them.
    let coveredByParentCount: Int
    let source: CleanupSource
    let advice: CleanupAdvice

    init(selection: [SelectedItem], source: CleanupSource, advice: CleanupAdvice = .none) {
        let split = SelectionMath.topLevel(selection)
        items = split.kept.sorted { $0.allocatedSize != $1.allocatedSize ? $0.allocatedSize > $1.allocatedSize : $0.path < $1.path }
        coveredByParentCount = split.nested.count
        self.source = source
        self.advice = advice
    }

    private init(items: [SelectedItem], coveredByParentCount: Int, source: CleanupSource, advice: CleanupAdvice) {
        self.items = items
        self.coveredByParentCount = coveredByParentCount
        self.source = source
        self.advice = advice
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.allocatedSize } }
    var containsUnmeasuredFolders: Bool { items.contains { !$0.isSizeKnown } }

    func excluding(_ paths: Set<String>) -> CleanupPlan {
        CleanupPlan(items: items.filter { !paths.contains($0.path) }, coveredByParentCount: coveredByParentCount, source: source, advice: advice)
    }

    /// Items that would leave no copy of their content behind. The engine always keeps these.
    var itemsWithoutRemainingCopy: [SelectedItem] {
        items.filter { advice.requiredCopies[$0.path]?.isEmpty == true }
    }

    /// Advisory notes shown before confirming. These don't block anything; the user decides.
    func warnings(homeDirectory: URL = SystemPaths.realHomeDirectory) -> [String] {
        var notes = advice.notes
        let lastCopies = itemsWithoutRemainingCopy.count
        if lastCopies > 0 {
            notes.append("Every copy of \(lastCopies == 1 ? "a file" : "\(lastCopies) files") is selected. MacCare always keeps one copy, so \(lastCopies == 1 ? "one copy stays" : "one copy of each stays") where it is.")
        }
        let folders = items.filter { $0.kind == .directory }.count
        if folders > 0 {
            notes.append("\(folders) folder\(folders == 1 ? "" : "s") will be moved with everything inside.")
        }
        let libraryPrefix = homeDirectory.appending(path: "Library").path + "/"
        let unexplained = items.filter { !advice.explainedPaths.contains($0.path) }
        let apps = unexplained.filter { $0.kind == .package && $0.category == .applications }.count
        if apps > 0 {
            notes.append("\(apps) application\(apps == 1 ? "" : "s") selected. Their settings and support files stay behind. Use Applications to uninstall an app together with its files.")
        }
        let inLibrary = unexplained.filter { $0.path.hasPrefix(libraryPrefix) }.count
        if inLibrary > 0 {
            notes.append("\(inLibrary) item\(inLibrary == 1 ? " is" : "s are") inside your Library folder, where apps keep their data. Removing \(inLibrary == 1 ? "it" : "them") may reset or break those apps.")
        }
        let hidden = unexplained.filter(\.isHidden).count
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
    /// The item's file system identifier, read right before it was moved. Moving to the Trash keeps
    /// it, so Restore can confirm the item in the Trash is the one MacCare put there.
    var fileIdentifier: UInt64?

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
    /// The item's file system identifier when it was moved, if known.
    let fileIdentifier: UInt64?
    /// When MacCare put the item back where it came from.
    var restoredDate: Date?

    var url: URL { URL(filePath: originalPath, directoryHint: kind.isContainer ? .isDirectory : .notDirectory) }
    var trashURL: URL? { trashPath.map { URL(filePath: $0, directoryHint: kind.isContainer ? .isDirectory : .notDirectory) } }
    var folderPath: String { (originalPath as NSString).deletingLastPathComponent }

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
        fileIdentifier = result.fileIdentifier
        restoredDate = nil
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

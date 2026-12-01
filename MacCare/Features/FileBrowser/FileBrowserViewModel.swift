import Foundation
import Observation

/// Size of a folder in the browser, measured in the background after the folder is listed.
enum FolderSizeStatus: Equatable, Sendable {
    case calculating
    case measured(FolderSize)
    case failed
}

/// One row in the browser table: an item plus its measured size if it's a folder.
struct BrowserRow: Identifiable, Equatable {
    let item: FileItem
    let folderSize: FolderSizeStatus?

    var id: String { item.id }
    var name: String { item.name }
    var kindDescription: String { item.typeDescription ?? "" }
    var sortDate: Date { item.modificationDate ?? .distantPast }

    /// Allocated size, or nil while a folder hasn't been measured.
    var knownSize: Int64? {
        if let size = item.allocatedSize { return size }
        if case .measured(let size) = folderSize { return size.allocatedSize }
        return nil
    }

    /// Unmeasured folders sort as smallest.
    var sortSize: Int64 { knownSize ?? -1 }

    var selectedItem: SelectedItem {
        SelectedItem(item: item, measuredFolderSize: item.isContainer ? knownSize : nil)
    }
}

@Observable
@MainActor
final class FileBrowserViewModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    enum KindFilter: String, CaseIterable, Identifiable {
        case all, folders, files
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All Items"
            case .folders: "Folders Only"
            case .files: "Files Only"
            }
        }
    }

    struct Breadcrumb: Identifiable, Equatable {
        let url: URL
        let name: String
        var id: String { url.path }
    }

    var selectedLocationID: UUID?
    /// The location currently open in the browser.
    private(set) var openedLocationID: UUID?
    private(set) var rootURL: URL?
    private(set) var currentURL: URL?
    private(set) var items: [FileItem] = []
    private(set) var unreadableCount = 0
    private(set) var state: LoadState = .idle
    private(set) var folderSizes: [String: FolderSizeStatus] = [:]

    var showHiddenFiles = false
    var searchText = ""
    var kindFilter: KindFilter = .all
    var categoryFilter: FileCategory?
    var sortOrder: [KeyPathComparator<BrowserRow>] = [KeyPathComparator(\BrowserRow.name, comparator: .localizedStandard)]
    var tableSelection: Set<BrowserRow.ID> = []

    private let access: any LocationAccessProviding
    private let lister: any DirectoryListing
    private let sizer: any FolderSizing
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var sizeTask: Task<Void, Never>?

    init(access: any LocationAccessProviding, lister: any DirectoryListing, sizer: any FolderSizing) {
        self.access = access
        self.lister = lister
        self.sizer = sizer
    }

    func ensureSelection(in locations: [ScanLocation]) {
        if let selectedLocationID, locations.contains(where: { $0.id == selectedLocationID }) { return }
        selectedLocationID = locations.first?.id
    }

    // MARK: - Navigation

    /// Opens a location at its root folder.
    func open(_ location: ScanLocation) async {
        cancelWork()
        state = .loading
        do {
            let root = try await access.rootURL(for: location)
            guard selectedLocationID == location.id else { return }
            openedLocationID = location.id
            rootURL = root
            navigate(to: root)
        } catch {
            openedLocationID = nil
            rootURL = nil
            currentURL = nil
            items = []
            state = .failed(error.localizedDescription)
        }
    }

    /// Navigates to a folder inside the current location. Folders outside it are refused,
    /// because the sandbox only grants access inside the chosen location.
    func navigate(to url: URL) {
        guard let rootURL, isWithinRoot(url, root: rootURL) else { return }
        currentURL = url
        tableSelection = []
        searchText = ""
        reload()
    }

    var canNavigateUp: Bool {
        guard let rootURL, let currentURL else { return false }
        return currentURL.standardizedFileURL.path != rootURL.standardizedFileURL.path
    }

    func navigateUp() {
        guard canNavigateUp, let currentURL else { return }
        navigate(to: currentURL.deletingLastPathComponent())
    }

    var breadcrumbs: [Breadcrumb] {
        guard let rootURL, let currentURL else { return [] }
        let rootPath = rootURL.standardizedFileURL.path
        let relative = currentURL.standardizedFileURL.path.dropFirst(rootPath.count)
        var crumbs = [Breadcrumb(url: rootURL, name: rootURL.lastPathComponent)]
        var url = rootURL
        for component in relative.split(separator: "/") {
            url = url.appending(path: String(component), directoryHint: .isDirectory)
            crumbs.append(Breadcrumb(url: url, name: String(component)))
        }
        return crumbs
    }

    // MARK: - Loading

    func reload() {
        guard let url = currentURL else { return }
        cancelWork()
        state = .loading
        let includeHidden = showHiddenFiles
        let lister = lister
        loadTask = Task { [weak self] in
            do {
                let contents = try await lister.list(url, includeHidden: includeHidden)
                guard let self, !Task.isCancelled, self.currentURL == url else { return }
                self.items = contents.items
                self.unreadableCount = contents.unreadableCount
                self.folderSizes = [:]
                self.state = .loaded
                self.measureFolders()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.currentURL == url else { return }
                self.items = []
                self.unreadableCount = 0
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    /// Measures subfolders one at a time in listing order. Cancelled when the folder changes.
    private func measureFolders() {
        let folders = items.filter(\.isContainer)
        guard !folders.isEmpty else { return }
        let sizer = sizer
        sizeTask = Task { [weak self] in
            for folder in folders {
                guard !Task.isCancelled else { return }
                self?.folderSizes[folder.id] = .calculating
                do {
                    let size = try await sizer.size(of: folder.url)
                    guard !Task.isCancelled else { return }
                    self?.folderSizes[folder.id] = .measured(size)
                } catch is CancellationError {
                    self?.folderSizes[folder.id] = nil
                    return
                } catch {
                    self?.folderSizes[folder.id] = .failed
                }
            }
        }
    }

    /// Removes items that were moved to the Trash from the listing, without reloading.
    func itemsWereRemoved(_ paths: [String]) {
        let removed = Set(paths)
        guard items.contains(where: { removed.contains($0.id) }) else { return }
        items.removeAll { removed.contains($0.id) }
        for path in removed { folderSizes.removeValue(forKey: path) }
        tableSelection.subtract(removed)
    }

    /// Lists the folder again if an item was put back into it.
    func itemsWereRestored(_ paths: [String]) {
        guard let currentURL else { return }
        let folder = PathNormalizer.normalizedPath(currentURL)
        if paths.contains(where: { PathNormalizer.normalizedPath(URL(filePath: $0).deletingLastPathComponent()) == folder }) {
            reload()
        }
    }

    private func cancelWork() {
        loadTask?.cancel()
        sizeTask?.cancel()
    }

    /// Waits for the current listing and folder measurement to finish. Used by tests.
    func waitForIdle() async {
        await loadTask?.value
        await sizeTask?.value
    }

    // MARK: - Rows

    /// Visible rows after search and filters, in the current sort order.
    var rows: [BrowserRow] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return items
            .filter { item in
                switch kindFilter {
                case .all: break
                case .folders: if !item.isContainer { return false }
                case .files: if item.isContainer { return false }
                }
                if let categoryFilter, item.isContainer || item.category != categoryFilter { return false }
                if !query.isEmpty, !item.name.localizedStandardContains(query) { return false }
                return true
            }
            .map { BrowserRow(item: $0, folderSize: folderSizes[$0.id]) }
            .sorted(using: sortOrder)
    }

    var isFiltering: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty || kindFilter != .all || categoryFilter != nil
    }

    private func isWithinRoot(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return path == rootPath || PathNormalizer.isDescendant(path, of: rootPath)
    }
}

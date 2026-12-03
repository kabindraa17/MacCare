import Foundation
import Observation

/// Drill-down position, sorting, and row highlighting for browsing a scan result.
/// Checked items live in the analyzer's `FileOperationsModel`.
@Observable
@MainActor
final class StorageAnalyzerViewModel {
    /// How the current folder's contents are shown.
    enum DisplayMode: String, CaseIterable, Identifiable {
        case list
        case treemap

        var id: String { rawValue }
        var title: String {
            switch self {
            case .list: "List"
            case .treemap: "Treemap"
            }
        }
        var systemImage: String {
            switch self {
            case .list: "list.bullet"
            case .treemap: "square.grid.3x3.square"
            }
        }
    }

    struct Breadcrumb: Identifiable, Equatable {
        /// Depth in the tree. 0 is the scan root.
        let id: Int
        let name: String
    }

    /// The location the next scan will use.
    var selectedLocationID: UUID?
    var sortOrder: [KeyPathComparator<FileNode>] = [KeyPathComparator(\FileNode.allocatedSize, order: .reverse)]
    var tableSelection: Set<FileNode.ID> = []
    var displayMode: DisplayMode = .list

    /// Names of the folders opened below the root, outermost first. Names rather than node references
    /// so the position survives the tree being rebuilt after items move to the Trash.
    private(set) var pathNames: [String] = []
    @ObservationIgnored private var pathResultID: UUID?
    @ObservationIgnored private var sortCache: (node: FileNode, order: [KeyPathComparator<FileNode>], children: [FileNode])?

    func ensureSelection(in locations: [ScanLocation]) {
        if let selectedLocationID, locations.contains(where: { $0.id == selectedLocationID }) { return }
        selectedLocationID = locations.first?.id
    }

    /// Folders from the root down to the current folder, excluding the root. Stops early if a folder
    /// on the path no longer exists.
    func resolvedPath(in result: ScanResult) -> [FileNode] {
        guard pathResultID == result.id else { return [] }
        var nodes: [FileNode] = []
        var current = result.root
        for name in pathNames {
            guard let next = current.children.first(where: { $0.name == name && $0.isContainer }) else { break }
            nodes.append(next)
            current = next
        }
        return nodes
    }

    func currentNode(in result: ScanResult) -> FileNode {
        resolvedPath(in: result).last ?? result.root
    }

    func currentFolderURL(in result: ScanResult) -> URL {
        resolvedPath(in: result).reduce(result.rootURL) { $0.appending(path: $1.name, directoryHint: .isDirectory) }
    }

    func breadcrumbs(in result: ScanResult) -> [Breadcrumb] {
        let nodes = [result.root] + resolvedPath(in: result)
        return nodes.enumerated().map { Breadcrumb(id: $0.offset, name: $0.element.name) }
    }

    /// The absolute URL of a node in the current folder.
    func url(of node: FileNode, in result: ScanResult) -> URL {
        currentFolderURL(in: result).appending(path: node.name, directoryHint: node.isContainer ? .isDirectory : .notDirectory)
    }

    /// A selectable item for a node in the current folder.
    func selectedItem(for node: FileNode, in result: ScanResult) -> SelectedItem {
        SelectedItem(node: node, url: url(of: node, in: result))
    }

    func open(_ node: FileNode, in result: ScanResult) {
        guard node.isContainer else { return }
        setPath(resolvedPath(in: result).map(\.name) + [node.name], for: result)
    }

    func navigate(toDepth depth: Int, in result: ScanResult) {
        setPath(Array(resolvedPath(in: result).prefix(depth).map(\.name)), for: result)
    }

    func navigateUp(in result: ScanResult) {
        let current = resolvedPath(in: result)
        guard !current.isEmpty else { return }
        setPath(current.dropLast().map(\.name), for: result)
    }

    /// Opens the folder containing `path` and highlights the item. Returns false if the path isn't
    /// in the result (for example, because it was moved to the Trash).
    @discardableResult
    func showItem(atPath path: String, in result: ScanResult) -> Bool {
        let rootPath = result.rootURL.path
        guard PathNormalizer.isDescendant(path, of: rootPath) else { return false }
        let relative = rootPath == "/" ? path.dropFirst() : path.dropFirst(rootPath.count + 1)
        let components = relative.split(separator: "/").map(String.init)
        guard let itemName = components.last else { return false }

        var folder = result.root
        for name in components.dropLast() {
            guard let next = folder.children.first(where: { $0.name == name && $0.isContainer }) else { return false }
            folder = next
        }
        guard let item = folder.children.first(where: { $0.name == itemName }) else { return false }
        setPath(Array(components.dropLast()), for: result)
        tableSelection = [item.id]
        return true
    }

    /// Opens the folder at `relativePath` below the root, such as "Library/Caches". If it's no
    /// longer in the result, opens the nearest folder above it that is. Returns true when the folder
    /// itself was opened.
    @discardableResult
    func openFolder(relativePath: String, in result: ScanResult) -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        var names: [String] = []
        var folder = result.root
        for name in components {
            guard let next = folder.children.first(where: { $0.name == name && $0.isContainer }) else { break }
            names.append(name)
            folder = next
        }
        setPath(names, for: result)
        return names.count == components.count
    }

    /// Children of `node` in the current sort order. Cached so large folders aren't re-sorted on every redraw.
    func sortedChildren(of node: FileNode) -> [FileNode] {
        if let cache = sortCache, cache.node === node, cache.order == sortOrder {
            return cache.children
        }
        let sorted = node.children.sorted(using: sortOrder)
        sortCache = (node, sortOrder, sorted)
        return sorted
    }

    private func setPath(_ names: [String], for result: ScanResult) {
        pathNames = names
        pathResultID = result.id
        tableSelection = []
    }
}

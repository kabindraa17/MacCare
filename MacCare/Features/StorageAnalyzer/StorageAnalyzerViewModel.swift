import Foundation
import Observation

/// Drill-down position, sorting, and selection for browsing a scan result.
@Observable
@MainActor
final class StorageAnalyzerViewModel {
    struct Breadcrumb: Identifiable, Equatable {
        /// Depth in the tree. 0 is the scan root.
        let id: Int
        let name: String
    }

    /// The location the next scan will use.
    var selectedLocationID: UUID?
    var sortOrder: [KeyPathComparator<FileNode>] = [KeyPathComparator(\FileNode.allocatedSize, order: .reverse)]
    var tableSelection: Set<FileNode.ID> = []

    /// Folders opened below the root, outermost first. Only valid for `pathResultID`.
    private(set) var path: [FileNode] = []
    @ObservationIgnored private var pathResultID: UUID?
    @ObservationIgnored private var sortCache: (node: FileNode, order: [KeyPathComparator<FileNode>], children: [FileNode])?

    func ensureSelection(in locations: [ScanLocation]) {
        if let selectedLocationID, locations.contains(where: { $0.id == selectedLocationID }) { return }
        selectedLocationID = locations.first?.id
    }

    func currentNode(in result: ScanResult) -> FileNode {
        effectivePath(for: result).last ?? result.root
    }

    func breadcrumbs(in result: ScanResult) -> [Breadcrumb] {
        let nodes = [result.root] + effectivePath(for: result)
        return nodes.enumerated().map { Breadcrumb(id: $0.offset, name: $0.element.name) }
    }

    /// The absolute URL of a node in the current folder.
    func url(of node: FileNode, in result: ScanResult) -> URL {
        let parent = effectivePath(for: result).reduce(result.rootURL) { $0.appending(path: $1.name) }
        return parent.appending(path: node.name)
    }

    func open(_ node: FileNode, in result: ScanResult) {
        guard node.isContainer else { return }
        var newPath = effectivePath(for: result)
        newPath.append(node)
        setPath(newPath, for: result)
    }

    func navigate(toDepth depth: Int, in result: ScanResult) {
        setPath(Array(effectivePath(for: result).prefix(depth)), for: result)
    }

    func navigateUp(in result: ScanResult) {
        let current = effectivePath(for: result)
        guard !current.isEmpty else { return }
        setPath(Array(current.dropLast()), for: result)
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

    private func effectivePath(for result: ScanResult) -> [FileNode] {
        pathResultID == result.id ? path : []
    }

    private func setPath(_ newPath: [FileNode], for result: ScanResult) {
        path = newPath
        pathResultID = result.id
        tableSelection = []
    }
}

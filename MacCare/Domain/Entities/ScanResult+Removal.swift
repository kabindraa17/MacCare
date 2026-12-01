import Foundation

extension ScanResult {
    /// Returns this result with the given items removed and all totals updated, so the analyzer
    /// stays accurate after items are moved to the Trash without needing a rescan.
    /// Paths outside the scan root are ignored. The result keeps its identity.
    func removing(paths: some Sequence<String>) -> ScanResult {
        let rootPath = rootURL.path
        let trie = RemovalTrie()
        for path in paths where PathNormalizer.isDescendant(path, of: rootPath) {
            let relative = rootPath == "/" ? path.dropFirst() : path.dropFirst(rootPath.count + 1)
            trie.insert(relative.split(separator: "/").map(String.init))
        }
        guard !trie.children.isEmpty else { return self }

        var updatedStatistics = statistics
        let newRoot = Self.rebuild(root, removing: trie, statistics: &updatedStatistics, threshold: options.largeFileThreshold)
        return ScanResult(
            id: id, rootURL: rootURL, root: newRoot, startedAt: startedAt, duration: duration,
            issues: issues, totalIssueCount: totalIssueCount, statistics: updatedStatistics, options: options
        )
    }

    private static func rebuild(_ node: FileNode, removing trie: RemovalTrie, statistics: inout ScanStatistics, threshold: Int64) -> FileNode {
        var children: [FileNode] = []
        children.reserveCapacity(node.children.count)
        for child in node.children {
            guard let subtrie = trie.children[child.name] else {
                children.append(child)
                continue
            }
            if subtrie.isTerminal {
                subtract(child, from: &statistics, threshold: threshold)
            } else if child.isContainer {
                children.append(rebuild(child, removing: subtrie, statistics: &statistics, threshold: threshold))
            } else {
                children.append(child)
            }
        }
        children.sort(by: FileNode.largestFirst)
        return .container(
            name: node.name, kind: node.kind, category: node.category, flags: node.flags,
            modificationDate: node.modificationDate, children: children
        )
    }

    private static func subtract(_ node: FileNode, from statistics: inout ScanStatistics, threshold: Int64) {
        if node.flags.contains(.hidden) { statistics.hiddenItemCount -= 1 }
        if node.isContainer {
            statistics.directoryCount -= 1
            if node.flags.contains(.otherVolume) { statistics.skippedVolumeCount -= 1 }
            for child in node.children {
                subtract(child, from: &statistics, threshold: threshold)
            }
            return
        }
        statistics.fileCount -= 1
        statistics.categoryAllocatedBytes[node.category, default: 0] -= node.allocatedSize
        if node.kind == .symlink { statistics.symlinkCount -= 1 }
        if node.flags.contains(.hardLinkDuplicate) { statistics.hardLinkDuplicateCount -= 1 }
        if node.kind == .file, node.allocatedSize >= threshold {
            statistics.largeFileCount -= 1
            statistics.largeFileBytes -= node.allocatedSize
        }
    }
}

private final class RemovalTrie {
    var children: [String: RemovalTrie] = [:]
    var isTerminal = false

    func insert(_ components: [String]) {
        guard !components.isEmpty else { return }
        var node = self
        for component in components {
            if node.isTerminal { return } // An ancestor is already removed.
            if let next = node.children[component] {
                node = next
            } else {
                let next = RemovalTrie()
                node.children[component] = next
                node = next
            }
        }
        node.isTerminal = true
        node.children = [:]
    }
}

import Foundation

/// Paths below a scan root, split into components, for rebuilding only the parts of a scanned
/// tree that lead to them.
final class PathTrie {
    var children: [String: PathTrie] = [:]
    var isTerminal = false

    /// Adds each path below `rootPath`, ignoring paths outside it.
    init(paths: some Sequence<String>, under rootPath: String) {
        for path in paths where PathNormalizer.isDescendant(path, of: rootPath) {
            let relative = rootPath == "/" ? path.dropFirst() : path.dropFirst(rootPath.count + 1)
            insert(relative.split(separator: "/").map(String.init))
        }
    }

    private init() {}

    /// Adds a path. A path below one that's already terminal adds nothing.
    func insert(_ components: [String]) {
        guard !components.isEmpty else { return }
        var node = self
        for component in components {
            if node.isTerminal { return }
            if let next = node.children[component] {
                node = next
            } else {
                let next = PathTrie()
                node.children[component] = next
                node = next
            }
        }
        node.isTerminal = true
        node.children = [:]
    }
}

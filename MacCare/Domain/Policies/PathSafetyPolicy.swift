import Foundation

enum PathNormalizer {
    /// Normalizes a path without resolving the item itself. If the item is a symbolic link, the
    /// result still names the link, not its destination, so a link is never mistaken for its target.
    /// Symlinks in parent folders are resolved, for example `/var` → `/private/var`.
    static func normalizedPath(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        guard path != "/" else { return "/" }
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath().path
        let name = standardized.lastPathComponent
        return parent == "/" ? "/" + name : parent + "/" + name
    }

    /// True when `path` is strictly inside `ancestor`.
    static func isDescendant(_ path: String, of ancestor: String) -> Bool {
        ancestor == "/" ? path != "/" : path.hasPrefix(ancestor + "/")
    }

    /// True when `path` is one of `paths` or inside one of them, for example a file whose folder
    /// moved to the Trash. Looks up each parent folder, so it's quick for many paths.
    static func isAtOrInside(_ path: String, anyOf paths: Set<String>) -> Bool {
        guard !paths.isEmpty else { return false }
        var current = path
        while true {
            if paths.contains(current) { return true }
            let parent = (current as NSString).deletingLastPathComponent
            guard !parent.isEmpty, parent != current else { return false }
            current = parent
        }
    }
}

/// Hard rules that block items from being moved to the Trash, whatever the user selected.
///
/// These are deliberately conservative. The advisory safety ratings in later cleanup modules are
/// separate. This policy only stops operations that should never happen.
struct PathSafetyPolicy: Sendable {
    /// `/var`, `/tmp` and `/etc` are listed alongside `/private` because `resolvingSymlinksInPath`
    /// strips the `/private` prefix, so those paths can appear in either spelling.
    static let defaultProtectedPrefixes = [
        "/System", "/bin", "/sbin", "/usr", "/private", "/var", "/tmp", "/etc", "/dev", "/cores", "/Library/Apple",
    ]

    let homePath: String
    let protectedPrefixes: [String]
    let protectedExactPaths: Set<String>

    init(homeDirectory: URL = SystemPaths.realHomeDirectory, protectedPrefixes: [String] = Self.defaultProtectedPrefixes) {
        let home = PathNormalizer.normalizedPath(homeDirectory)
        homePath = home
        self.protectedPrefixes = protectedPrefixes
        let homeChildren = [
            "Library", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music",
            "Public", "Applications", ".Trash", "Library/Mobile Documents",
        ].map { home + "/" + $0 }
        protectedExactPaths = Set(["/", "/Applications", "/Library", "/Users", "/Volumes", "/opt", "/Network", home] + homeChildren)
    }

    /// Returns why `url` must not be moved to the Trash, or `nil` if it's allowed.
    /// - Parameters:
    ///   - allowedRoots: Folders the user granted access to. Items must be strictly inside one.
    ///   - userProtected: Folders the user protected in Settings. Neither they, anything inside
    ///     them, nor any folder containing them may be moved.
    func violation(forItemAt url: URL, allowedRoots: [URL], userProtected: [String] = []) -> String? {
        let path = PathNormalizer.normalizedPath(url)
        let name = url.lastPathComponent

        if protectedExactPaths.contains(path) {
            return "“\(name)” is an essential folder. MacCare never moves it to the Trash."
        }
        if protectedPrefixes.contains(where: { path == $0 || PathNormalizer.isDescendant(path, of: $0) }) {
            return "“\(name)” is part of macOS and is protected."
        }
        if PathNormalizer.isDescendant(path, of: homePath + "/.Trash") {
            return "“\(name)” is already in the Trash."
        }
        for protected in userProtected.map({ PathNormalizer.normalizedPath(URL(filePath: $0)) }) {
            if path == protected || PathNormalizer.isDescendant(path, of: protected) {
                return "“\(name)” is in “\((protected as NSString).lastPathComponent)”, a folder you protected in Settings."
            }
            if PathNormalizer.isDescendant(protected, of: path) {
                return "“\(name)” contains “\((protected as NSString).lastPathComponent)”, a folder you protected in Settings."
            }
        }

        let roots = allowedRoots.map(PathNormalizer.normalizedPath)
        if roots.contains(path) {
            return "“\(name)” is one of your scan locations. MacCare doesn't move whole scan locations to the Trash."
        }
        guard roots.contains(where: { PathNormalizer.isDescendant(path, of: $0) }) else {
            return "“\(name)” is outside the folders you've given MacCare access to."
        }
        return nil
    }
}

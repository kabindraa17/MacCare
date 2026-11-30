import AppKit

/// Finder integration through `NSWorkspace` and the general pasteboard.
@MainActor
struct WorkspaceFileActions: FileActionsPerforming {
    func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    func revealInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func openContainingFolder(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url.deletingLastPathComponent())
    }

    func copyPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }
}

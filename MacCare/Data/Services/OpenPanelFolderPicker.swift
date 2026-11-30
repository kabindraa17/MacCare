import AppKit

/// Folder picker backed by `NSOpenPanel`. Folders chosen here are granted to the sandboxed app
/// for the current session, and are then saved as security-scoped bookmarks.
@MainActor
struct OpenPanelFolderPicker: FolderPicking {
    func pickFolders(prompt: String, message: String, startingAt directory: URL?) async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = prompt
        panel.message = message
        panel.directoryURL = directory

        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        return response == .OK ? panel.urls : []
    }
}

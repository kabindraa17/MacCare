import AppKit
import Foundation
import os

enum SystemPaths {
    /// The user's real home folder. Inside the sandbox, `FileManager.homeDirectoryForCurrentUser`
    /// returns the app container instead, which is the wrong place to start the folder picker.
    static var realHomeDirectory: URL {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(filePath: String(cString: directory), directoryHint: .isDirectory)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// The volume to report capacity for on the dashboard (the startup volume).
    static let startupVolume = URL(filePath: "/", directoryHint: .isDirectory)
}

enum SystemSettingsLink {
    private static let fullDiskAccess = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    @MainActor
    static func openFullDiskAccess() {
        guard let url = URL(string: fullDiskAccess) else { return }
        if !NSWorkspace.shared.open(url) {
            Logger.app.error("Failed to open the Full Disk Access pane in System Settings")
        }
    }

    /// Opens MacCare's page in System Settings > Notifications.
    @MainActor
    static func openNotifications() {
        let id = Bundle.main.bundleIdentifier ?? "com.kabindra.MacCare"
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") else { return }
        if !NSWorkspace.shared.open(url) {
            Logger.app.error("Failed to open the Notifications pane in System Settings")
        }
    }
}

extension Logger {
    static let app = Logger(subsystem: "com.kabindra.MacCare", category: "app")
    static let scanning = Logger(subsystem: "com.kabindra.MacCare", category: "scanning")
    static let persistence = Logger(subsystem: "com.kabindra.MacCare", category: "persistence")
}

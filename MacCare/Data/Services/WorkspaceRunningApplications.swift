import AppKit

/// Reads running apps from `NSWorkspace`.
@MainActor
struct WorkspaceRunningApplications: RunningApplicationsProviding {
    func runningApplications() -> [String: String] {
        var apps: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let identifier = app.bundleIdentifier else { continue }
            apps[identifier] = app.localizedName ?? identifier
        }
        return apps
    }
}

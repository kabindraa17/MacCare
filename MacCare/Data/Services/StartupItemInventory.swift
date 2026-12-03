import Foundation

/// Finds launch agents, launch daemons and app login item helpers. Reads their files only; never
/// loads, unloads or changes anything. Must run off the main actor.
protocol StartupItemFinding: Sendable {
    func startupItems(home: URL, apps: [InstalledApp]) async -> StartupListing
}

/// Reads the launch agent folders and the apps' bundles with `FileManager`.
actor StartupItemInventory: StartupItemFinding {
    /// Folders outside apps, with their scope.
    private let systemFolders: [(URL, StartupItem.Scope)]
    /// Whether to list items whose label starts with `com.apple.`. Startup leaves them out as parts
    /// of macOS; Security Check lists them, since software that wants to look like part of macOS
    /// uses such names, and checks who signed them.
    private let includesAppleLabels: Bool

    init(
        systemFolders: [(URL, StartupItem.Scope)] = [
            (URL(filePath: "/Library/LaunchAgents", directoryHint: .isDirectory), .allUsers),
            (URL(filePath: "/Library/LaunchDaemons", directoryHint: .isDirectory), .system),
        ],
        includesAppleLabels: Bool = false
    ) {
        self.systemFolders = systemFolders
        self.includesAppleLabels = includesAppleLabels
    }

    func startupItems(home: URL, apps: [InstalledApp]) -> StartupListing {
        var listing = StartupListing(items: [], unreadableFolders: [])
        let folders = [(home.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory), StartupItem.Scope.user)] + systemFolders
        for (folder, scope) in folders {
            readLaunchFolder(folder, scope: scope, appURL: nil, apps: apps, into: &listing, reportUnreadable: true)
        }
        for app in apps where !app.isAppleApp {
            if Task.isCancelled { break }
            let library = app.url.appending(path: "Contents/Library", directoryHint: .isDirectory)
            for folder in ["LaunchAgents", "LaunchDaemons"] {
                readLaunchFolder(library.appending(path: folder), scope: .app, appURL: app.url, apps: apps, into: &listing, reportUnreadable: false)
            }
            readLoginItems(library.appending(path: "LoginItems"), of: app, into: &listing)
        }
        listing.items.sort { ($0.ownerName ?? $0.label).localizedStandardCompare($1.ownerName ?? $1.label) == .orderedAscending }
        return listing
    }

    private func readLaunchFolder(
        _ folder: URL, scope: StartupItem.Scope, appURL: URL?, apps: [InstalledApp],
        into listing: inout StartupListing, reportUnreadable: Bool
    ) {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        } catch {
            if reportUnreadable, ScanIssue.Kind.classify(error) != .vanished { listing.unreadableFolders.append(folder.path) }
            return
        }
        for file in files where file.pathExtension == "plist" {
            guard let plist = NSDictionary(contentsOf: file) as? [String: Any] else { continue }
            let label = plist["Label"] as? String ?? file.deletingPathExtension().lastPathComponent
            // Apple's own background tasks are part of macOS.
            if !includesAppleLabels && label.lowercased().hasPrefix("com.apple.") { continue }
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            listing.items.append(StartupItem.launchItem(
                plist: plist, url: file, scope: scope, appURL: appURL, apps: apps,
                modificationDate: modified, stateOf: Self.programState
            ))
        }
    }

    /// Helper apps an app opens at login, registered with `SMAppService` or the older login item API.
    private func readLoginItems(_ folder: URL, of app: InstalledApp, into listing: inout StartupListing) {
        guard let helpers = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
        for helper in helpers where helper.pathExtension == "app" {
            let info = NSDictionary(contentsOf: helper.appending(path: "Contents/Info.plist")) as? [String: Any] ?? [:]
            listing.items.append(StartupItem(
                url: helper,
                label: info["CFBundleIdentifier"] as? String ?? helper.deletingPathExtension().lastPathComponent,
                scope: .app,
                programPath: helper.path,
                programState: .present,
                runsAtLoad: true,
                keepsRunning: false,
                isDisabled: false,
                ownerName: app.name,
                ownerMatch: .insideApp,
                modificationDate: nil
            ))
        }
    }

    /// Checks a program without opening it. A program macOS won't let MacCare look at is unknown,
    /// not missing.
    static func programState(_ path: String) -> StartupItem.ProgramState {
        guard path.hasPrefix("/") else { return .unknown }
        do {
            _ = try URL(filePath: path).resourceValues(forKeys: [.isRegularFileKey])
            return .present
        } catch {
            return ScanIssue.Kind.classify(error) == .vanished ? .missing : .unknown
        }
    }
}

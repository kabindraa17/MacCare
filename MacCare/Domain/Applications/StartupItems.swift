import Foundation

/// Something that starts when you log in or runs in the background: a launch agent or daemon, or a
/// login item helper inside an app. These are what System Settings lists under Login Items >
/// Allow in the Background.
///
/// MacCare reads these files but can't see whether macOS has allowed each one, or the apps listed
/// under Open at Login. System Settings shows both.
struct StartupItem: Identifiable, Sendable, Hashable {
    enum Scope: String, CaseIterable, Identifiable, Sendable {
        /// `~/Library/LaunchAgents`: starts when you log in. Yours, so MacCare can move it.
        case user
        /// `/Library/LaunchAgents`: starts when anyone logs in.
        case allUsers
        /// `/Library/LaunchDaemons`: runs in the background as the system, even before login.
        case system
        /// Inside an app, registered by the app itself.
        case app

        var id: String { rawValue }

        var title: String {
            switch self {
            case .user: "In Your Library Folder"
            case .allUsers: "For All Users"
            case .system: "System Background Tasks"
            case .app: "Inside Apps"
            }
        }

        var explanation: String {
            switch self {
            case .user: "Start when you log in. You can move these to the Trash. They stop after you log out or restart."
            case .allUsers: "Start when anyone logs in. Removing them needs an administrator, so use the app's settings or uninstall the app."
            case .system: "Run as the system, even before anyone logs in. Removing them needs an administrator, so use the app's settings or uninstall the app."
            case .app: "Apps register these themselves, and they run only if you allow them in System Settings. They go away when you uninstall the app."
            }
        }
    }

    /// How MacCare knows which app an item belongs to.
    enum OwnerMatch: Sendable, Hashable {
        /// The item is inside the app, or the program it starts is.
        case insideApp
        /// Its label starts with the app's bundle identifier, as `com.example.Editor.helper` does.
        case label
        /// Only the developer matches, as with `com.google.keystone` and Chrome. The item may
        /// belong to another app by the same developer, such as an updater.
        case developer
    }

    /// Whether the program the item starts is still there.
    enum ProgramState: Sendable, Hashable {
        case present
        /// It's gone, usually because the app it came with was deleted. The item does nothing but
        /// make macOS try, and fail, to start it.
        case missing
        /// MacCare couldn't check, as for programs in folders macOS protects.
        case unknown
    }

    /// The launch agent's file, or the helper app.
    let url: URL
    let label: String
    let scope: Scope
    /// The program it starts.
    let programPath: String?
    let programState: ProgramState
    /// Starts at login (or at startup, for daemons).
    let runsAtLoad: Bool
    /// macOS restarts it whenever it stops.
    let keepsRunning: Bool
    /// Turned off in its file.
    let isDisabled: Bool
    /// The app it belongs to, or for a developer match, an app by the same developer.
    let ownerName: String?
    let ownerMatch: OwnerMatch?
    let modificationDate: Date?
    /// The arguments it starts its program with. When the program is a shell or another
    /// interpreter, these say which script or command it runs.
    var arguments: [String] = []

    var id: String { url.path }
    var path: String { url.path }
    var isBroken: Bool { programState == .missing }
    /// Only items in your own Library folder can be moved. The others belong to an administrator
    /// or to an app.
    var canMoveToTrash: Bool { scope == .user }

    var selectedItem: SelectedItem {
        SelectedItem(
            identity: FileIdentity(path: path, kind: .file, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
            name: url.lastPathComponent,
            category: .other,
            allocatedSize: 0,
            isSizeKnown: false,
            isHidden: false
        )
    }

    /// Builds an item from a launch agent or daemon property list. `appURL` is the app the file
    /// is inside, if any: its `BundleProgram` is relative to that app. `stateOf` checks a program.
    static func launchItem(
        plist: [String: Any],
        url: URL,
        scope: Scope,
        appURL: URL? = nil,
        apps: [InstalledApp],
        modificationDate: Date? = nil,
        stateOf: (String) -> ProgramState
    ) -> StartupItem {
        let label = plist["Label"] as? String ?? url.deletingPathExtension().lastPathComponent
        var program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
        if let bundleProgram = plist["BundleProgram"] as? String, let appURL {
            program = appURL.appending(path: bundleProgram).path
        }
        let keepAlive: Bool
        switch plist["KeepAlive"] {
        case let value as Bool: keepAlive = value
        case let value as [String: Any]: keepAlive = !value.isEmpty
        default: keepAlive = false
        }
        let owner = owner(label: label, programPath: program, appURL: appURL, apps: apps)
        return StartupItem(
            url: url,
            label: label,
            scope: scope,
            programPath: program,
            programState: program.map(stateOf) ?? .unknown,
            runsAtLoad: plist["RunAtLoad"] as? Bool ?? false,
            keepsRunning: keepAlive,
            isDisabled: plist["Disabled"] as? Bool ?? false,
            ownerName: owner?.name,
            ownerMatch: owner?.match,
            modificationDate: modificationDate,
            arguments: Array((plist["ProgramArguments"] as? [String] ?? []).dropFirst())
        )
    }

    /// The app an item belongs to: the app it's inside or whose bundle holds its program, or else
    /// an app whose bundle identifier starts its label (or shares its developer, as with
    /// `com.google.keystone` and `com.google.Chrome`).
    static func owner(label: String, programPath: String?, appURL: URL?, apps: [InstalledApp]) -> (name: String, match: OwnerMatch)? {
        if let appURL, let app = apps.first(where: { $0.url.path == appURL.path }) {
            return (app.name, .insideApp)
        }
        if let programPath, let app = apps.first(where: { programPath.hasPrefix($0.url.path + "/") }) {
            return (app.name, .insideApp)
        }
        let lowered = label.lowercased()
        let withIdentifiers = apps.filter { $0.bundleIdentifier != nil && !$0.isAppleApp }
        if let app = withIdentifiers.first(where: { lowered.hasPrefix($0.bundleIdentifier!.lowercased()) }) {
            return (app.name, .label)
        }
        let developer = lowered.split(separator: ".").prefix(2).joined(separator: ".")
        if developer.contains("."),
           let app = withIdentifiers.first(where: { $0.bundleIdentifier!.lowercased().split(separator: ".").prefix(2).joined(separator: ".") == developer }) {
            return (app.name, .developer)
        }
        return nil
    }
}

/// Startup items found, and folders MacCare couldn't read.
struct StartupListing: Sendable {
    var items: [StartupItem]
    var unreadableFolders: [String]
}

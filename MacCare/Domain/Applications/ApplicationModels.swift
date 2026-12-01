import Foundation

/// An app found in an Applications folder.
struct InstalledApp: Identifiable, Sendable, Hashable {
    let url: URL
    /// The name Finder shows, without “.app”.
    let name: String
    let bundleIdentifier: String?
    let version: String?
    /// Other names the app may give its folders, such as its bundle and executable names.
    let alternateNames: [String]
    let isFromAppStore: Bool
    let fileIdentifier: UInt64?
    /// When the app was last opened, as recorded by Spotlight.
    let lastUsedDate: Date?
    /// When the app was added to this Mac, as recorded by Spotlight.
    var addedDate: Date? = nil

    var id: String { url.path }
    var path: String { url.path }
    /// Apps that come with macOS. MacCare never offers to remove them.
    var isAppleApp: Bool { bundleIdentifier?.lowercased().hasPrefix("com.apple.") == true }

    /// Every name the app may use for its folders, without duplicates.
    var folderNames: [String] {
        var seen = Set<String>()
        return ([name] + alternateNames).filter { name in
            name.count >= 3 && !name.contains("/") && seen.insert(name.lowercased()).inserted
        }
    }

    func selectedItem(allocatedSize: Int64?) -> SelectedItem {
        SelectedItem(
            identity: FileIdentity(path: path, kind: .package, fileIdentifier: fileIdentifier, logicalSize: nil, modificationDate: nil),
            name: url.lastPathComponent,
            category: .applications,
            allocatedSize: allocatedSize ?? 0,
            isSizeKnown: allocatedSize != nil,
            isHidden: false
        )
    }
}

/// The places in the Library folder where apps keep files, with what removing them does.
enum AppFileKind: String, Sendable, CaseIterable, Identifiable {
    case applicationSupport
    case caches
    case preferences
    case savedState
    case logs
    case httpStorage
    case webKit
    case cookies
    case containers
    case groupContainers
    case applicationScripts
    case launchAgents

    var id: String { rawValue }

    /// The folder inside Library.
    var folder: String {
        switch self {
        case .applicationSupport: "Application Support"
        case .caches: "Caches"
        case .preferences: "Preferences"
        case .savedState: "Saved Application State"
        case .logs: "Logs"
        case .httpStorage: "HTTPStorages"
        case .webKit: "WebKit"
        case .cookies: "Cookies"
        case .containers: "Containers"
        case .groupContainers: "Group Containers"
        case .applicationScripts: "Application Scripts"
        case .launchAgents: "LaunchAgents"
        }
    }

    var title: String {
        switch self {
        case .applicationSupport: "App Data"
        case .caches: "Cache"
        case .preferences: "Settings"
        case .savedState: "Saved Window State"
        case .logs: "Logs"
        case .httpStorage, .webKit: "Web Data"
        case .cookies: "Cookies"
        case .containers: "App Container"
        case .groupContainers: "Shared Container"
        case .applicationScripts: "Scripts"
        case .launchAgents: "Background Task"
        }
    }

    var explanation: String {
        switch self {
        case .applicationSupport: "Data the app keeps, which may include your documents, libraries or databases."
        case .caches: "Files kept so the app loads faster. Safe to remove."
        case .preferences: "The app's settings. Without them, it starts with default settings."
        case .savedState: "Which windows were open, so they can reopen. Safe to remove."
        case .logs: "Records of what the app did. Only useful when troubleshooting."
        case .httpStorage, .webKit: "Web content the app downloaded or stored, such as sign-ins to websites."
        case .cookies: "Website cookies, which may keep you signed in."
        case .containers: "Everything a sandboxed app stores, which may include your documents. macOS may ask for permission before it's moved."
        case .groupContainers: "Data shared between the app and its helpers or other apps from the same developer."
        case .applicationScripts: "Scripts the app's extensions may run."
        case .launchAgents: "Starts part of the app automatically when you log in. Removing it takes effect after you log out."
        }
    }

    var safety: CleanupSafety {
        switch self {
        case .caches, .savedState, .logs, .httpStorage, .webKit: .safe
        case .preferences, .cookies, .applicationScripts, .launchAgents: .review
        case .applicationSupport, .containers, .groupContainers: .caution
        }
    }

    var systemImage: String {
        switch self {
        case .applicationSupport: "externaldrive"
        case .caches: "internaldrive"
        case .preferences: "gearshape"
        case .savedState: "macwindow"
        case .logs: "doc.plaintext"
        case .httpStorage, .webKit, .cookies: "globe"
        case .containers, .groupContainers: "shippingbox"
        case .applicationScripts: "applescript"
        case .launchAgents: "power"
        }
    }

    /// macOS protects other apps' containers, so MacCare doesn't look inside to measure them.
    var isProtectedByMacOS: Bool {
        self == .containers || self == .groupContainers
    }
}

/// A file or folder in the Library folder that belongs to an app.
struct AppSupportItem: Identifiable, Sendable, Hashable {
    let url: URL
    let fileKind: AppFileKind
    let nodeKind: FileNode.Kind
    /// `nil` when it wasn't measured, as with containers macOS protects.
    let allocatedSize: Int64?
    let modificationDate: Date?
    /// Found by the app's name rather than its bundle identifier, so it's less certain to be the app's.
    let matchedByName: Bool

    var id: String { url.path }
    var path: String { url.path }
    var name: String { url.lastPathComponent }

    var safety: CleanupSafety { matchedByName ? max(fileKind.safety, .review) : fileKind.safety }

    /// Support files are checked only for being the same kind of item before they're moved: apps
    /// rewrite their settings and caches all the time, so sizes and dates are expected to change.
    var selectedItem: SelectedItem {
        SelectedItem(
            identity: FileIdentity(path: path, kind: nodeKind, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
            name: name,
            category: .other,
            allocatedSize: allocatedSize ?? 0,
            isSizeKnown: allocatedSize != nil,
            isHidden: false
        )
    }
}

/// Files named after an app that MacCare couldn't find on this Mac.
struct LeftoverGroup: Identifiable, Sendable {
    let bundleIdentifier: String
    /// Largest first.
    let items: [AppSupportItem]
    /// An installed app from the same developer, which may use these files too.
    let relatedAppName: String?

    var id: String { bundleIdentifier }
    var totalBytes: Int64 { items.reduce(0) { $0 + ($1.allocatedSize ?? 0) } }
    var hasUnmeasuredItems: Bool { items.contains { $0.allocatedSize == nil } }
    var safety: CleanupSafety { relatedAppName != nil ? .caution : .review }

    func removing(paths: Set<String>) -> LeftoverGroup {
        LeftoverGroup(bundleIdentifier: bundleIdentifier, items: items.filter { !paths.contains($0.path) }, relatedAppName: relatedAppName)
    }
}

enum BundleIdentifier {
    /// True for names shaped like a bundle identifier, such as “com.example.App”: at least three
    /// parts separated by dots, made of letters, digits, hyphens and underscores.
    static func looksLikeBundleIdentifier(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let first = parts.first?.first, first.isLetter else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    /// The identifier and its shorter forms, longest first, down to three parts. Helpers and
    /// extensions add parts to their app's identifier, as in “com.example.App.Helper”.
    static func candidates(for identifier: String) -> [String] {
        var parts = identifier.split(separator: ".").map(String.init)
        var result: [String] = []
        while parts.count >= 3 {
            result.append(parts.joined(separator: "."))
            parts.removeLast()
        }
        return result
    }

    /// The developer part, such as “com.example”.
    static func vendor(of identifier: String) -> String? {
        let parts = identifier.lowercased().split(separator: ".")
        guard parts.count >= 3 else { return nil }
        return parts.prefix(2).joined(separator: ".")
    }
}

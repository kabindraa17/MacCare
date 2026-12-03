import Foundation

/// How confident MacCare is that removing an item is harmless. Ratings are advice: the user decides.
enum CleanupSafety: Int, CaseIterable, Identifiable, Comparable, Sendable {
    /// Rebuilt automatically when needed.
    case safe
    /// Usually fine, but it may take a download or a rebuild to get back, or change how an app behaves.
    case review
    /// May hold something that's hard or impossible to get back.
    case caution

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .safe: "Safe"
        case .review: "Review"
        case .caution: "Caution"
        }
    }

    var summary: String {
        switch self {
        case .safe: "Rebuilt automatically when needed. Apps may be slower the first time."
        case .review: "Usually fine to remove, but check first. It may need to be downloaded or rebuilt again."
        case .caution: "Only remove this if you're sure. It may be hard or impossible to get back."
        }
    }

    static func < (lhs: CleanupSafety, rhs: CleanupSafety) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A kind of item that can usually be removed, such as app caches or Xcode's derived data, with
/// where to find it, why it's there, and what removing it does.
struct CleanupRule: Identifiable, Sendable {
    enum Location: Sendable {
        /// Items inside these folders (paths relative to the home folder), `depth` levels down.
        /// Intermediate levels must be ordinary folders.
        case inside([String], depth: Int = 1)
        /// These folders themselves (paths relative to the home folder).
        case folders([String])
        /// Folders with this name next to one of the marker files, in project folders. Projects are
        /// looked for outside the Library folder and outside hidden folders, where tools keep their
        /// own private copies that must not be touched.
        case project(folderName: String, markers: [String])
    }

    /// A per-item adjustment, decided from the item's name.
    enum ItemRating: Sendable, Equatable {
        case standard
        case exclude
        case rated(CleanupSafety, note: String)
    }

    let id: String
    let title: String
    /// The tool or app the items belong to, such as “Xcode”. Shown as a label.
    let tool: String?
    let systemImage: String
    /// What the items are and what happens if they're removed.
    let explanation: String
    let safety: CleanupSafety
    let location: Location
    /// Item kinds to include. Symbolic links are never included.
    var kinds: Set<FileNode.Kind> = [.file, .directory, .package]
    /// Lowercased extensions without the dot. `nil` matches any.
    var extensions: Set<String>?
    var excludedNames: Set<String> = []
    /// Bundle identifiers of apps that use these items. If one is running, MacCare warns first.
    var appBundleIDs: [String] = []
    /// The item's name is an app's bundle identifier, as with per-app cache folders.
    var itemNameIsBundleID = false
    var rateItem: (@Sendable (String) -> ItemRating)?
    /// Items changed more recently than this may still be in use, so they're rated more carefully.
    var recentChange: RecentChange?

    struct RecentChange: Sendable {
        let within: TimeInterval
        let safety: CleanupSafety
        let note: String
    }

    func admits(_ node: FileNode) -> Bool {
        guard node.kind != .symlink, kinds.contains(node.kind), !excludedNames.contains(node.name) else { return false }
        if let extensions {
            return extensions.contains((node.name as NSString).pathExtension.lowercased())
        }
        return true
    }

    /// Paths, relative to the home folder, that this rule looks in or claims.
    var anchoredPaths: [String] {
        switch location {
        case .inside(let paths, _), .folders(let paths): paths
        case .project: []
        }
    }
}

/// The rules each cleanup module uses.
enum CleanupRuleSet {
    // MARK: Smart Junk Cleaner

    static let junk: [CleanupRule] = [
        CleanupRule(
            id: "junk.caches",
            title: "App Caches",
            tool: nil,
            systemImage: "internaldrive",
            explanation: "Files apps keep so they can load things faster. Apps rebuild them as needed, so they may be slower the first time. Quit an app before removing its cache.",
            safety: .safe,
            location: .inside(["Library/Caches"]),
            itemNameIsBundleID: true,
            rateItem: rateCache
        ),
        CleanupRule(
            id: "junk.logs",
            title: "App Logs",
            tool: nil,
            systemImage: "doc.plaintext",
            explanation: "Records apps keep of what they did. They help when troubleshooting a problem and aren't needed otherwise. Apps start new logs as needed.",
            safety: .safe,
            location: .inside(["Library/Logs"]),
            excludedNames: ["DiagnosticReports"]
        ),
        CleanupRule(
            id: "junk.crashReports",
            title: "Crash & Diagnostic Reports",
            tool: nil,
            systemImage: "exclamationmark.bubble",
            explanation: "Reports macOS writes when an app crashes or stops responding. They're only useful for reporting a problem to a developer.",
            safety: .safe,
            location: .inside(["Library/Logs/DiagnosticReports", "Library/Logs/DiagnosticReports/Retired"]),
            kinds: [.file]
        ),
        CleanupRule(
            id: "junk.deviceUpdates",
            title: "iPhone & iPad Software Updates",
            tool: nil,
            systemImage: "iphone.and.arrow.forward",
            explanation: "Copies of iOS and iPadOS kept after updating or restoring a device from this Mac. Finder downloads the current version again when it's needed.",
            safety: .safe,
            location: .inside(["Library/iTunes/iPhone Software Updates", "Library/iTunes/iPad Software Updates"]),
            kinds: [.file],
            extensions: ["ipsw"]
        ),
        CleanupRule(
            id: "junk.installers",
            title: "Installers in Downloads",
            tool: nil,
            systemImage: "shippingbox",
            explanation: "Disk images and installer packages you downloaded. Once an app is installed you usually don't need its installer, but you'd need to download it again to reinstall.",
            safety: .review,
            location: .inside(["Downloads"]),
            kinds: [.file, .package],
            extensions: ["dmg", "pkg", "mpkg", "xip"]
        ),
        CleanupRule(
            id: "junk.savedState",
            title: "Saved Window State",
            tool: nil,
            systemImage: "macwindow.on.rectangle",
            explanation: "Lets apps reopen their windows where you left them. If it's removed, the app starts without restoring its windows. Your documents aren't affected.",
            safety: .review,
            location: .inside(["Library/Saved Application State"]),
            extensions: ["savedstate"]
        ),
        CleanupRule(
            id: "junk.incompleteDownloads",
            title: "Incomplete Downloads",
            tool: nil,
            systemImage: "arrow.down.circle.dotted",
            explanation: "Downloads that stopped before they finished. Browsers can't open them, and resuming usually means starting the download again. A download that's still running looks the same, so check that your browser has finished.",
            safety: .review,
            location: .inside(["Downloads"]),
            kinds: [.file, .directory, .package],
            extensions: ["download", "crdownload", "part", "partial", "opdownload"],
            appBundleIDs: ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "com.operasoftware.Opera", "com.brave.Browser"],
            recentChange: .init(within: 86_400, safety: .caution, note: "Changed in the last day. It may still be downloading.")
        ),
        CleanupRule(
            id: "junk.mailDownloads",
            title: "Mail Attachment Copies",
            tool: "Mail",
            systemImage: "paperclip",
            explanation: "Copies Mail saves when you open or Quick Look an attachment. Mail makes a new copy from the email the next time you open one. If you edited an attachment after opening it from Mail, your changes are saved only here, so keep anything you changed.",
            safety: .review,
            location: .inside(["Library/Containers/com.apple.mail/Data/Library/Mail Downloads"]),
            appBundleIDs: ["com.apple.mail"]
        ),
        CleanupRule(
            id: "junk.adobeMediaCache",
            title: "Adobe Media Cache",
            tool: "Adobe",
            systemImage: "film.stack",
            explanation: "Audio and video previews Premiere Pro, After Effects and other Adobe apps create when you import media. They're rebuilt when you open a project, which can take a while for long footage.",
            safety: .safe,
            location: .folders([
                "Library/Application Support/Adobe/Common/Media Cache Files",
                "Library/Application Support/Adobe/Common/Media Cache",
            ]),
            appBundleIDs: ["com.adobe.PremierePro", "com.adobe.AfterEffects", "com.adobe.Audition", "com.adobe.mediaencoder"]
        ),
        CleanupRule(
            id: "junk.deviceBackups",
            title: "iPhone & iPad Backups",
            tool: nil,
            systemImage: "externaldrive.badge.timemachine",
            explanation: "Backups of your devices made with Finder. Each one can restore a device to how it was. Only remove a backup if the device is backed up to iCloud or a newer backup, or you no longer have it.",
            safety: .caution,
            location: .inside(["Library/Application Support/MobileSync/Backup"]),
            kinds: [.directory]
        ),
    ]

    /// Caches that hold account, sync or security state. They're left out entirely: removing them
    /// can force iCloud to sync again or sign you out, even though they're named caches.
    static let protectedCacheNames: Set<String> = [
        "com.apple.bird", "CloudKit", "com.apple.cloudd", "com.apple.CloudDocs", "com.apple.CloudPhotosConfiguration",
        "com.apple.akd", "com.apple.iCloudHelper", "com.apple.ap.adprivacyd", "com.apple.containermanagerd",
        "com.apple.HomeKit", "com.apple.homed", "FamilyCircle", "com.apple.findmy.fmipcore", "com.apple.findmy.fmfcore",
        "com.apple.Safari.SafeBrowsing", "com.apple.passd", "com.apple.amsengagementd", "com.apple.icloud.fmfd",
        "com.apple.nsservicescache.plist", "com.apple.iconservices.store", "com.apple.iconservices",
    ]

    static func rateCache(_ name: String) -> CleanupRule.ItemRating {
        if protectedCacheNames.contains(name) { return .exclude }
        if name.hasPrefix("com.apple.") {
            return .rated(.review, note: "Used by macOS or an Apple app. It's rebuilt, but the app may need restarting.")
        }
        return .standard
    }

    // MARK: Developer Cleanup

    static let developer: [CleanupRule] = [
        // Xcode
        CleanupRule(
            id: "dev.xcode.derivedData",
            title: "Derived Data",
            tool: "Xcode",
            systemImage: "hammer",
            explanation: "Build products, indexes and logs for each project. Xcode rebuilds them the next time you build or open the project, which takes longer the first time.",
            safety: .safe,
            location: .inside(["Library/Developer/Xcode/DerivedData"]),
            appBundleIDs: [xcode]
        ),
        CleanupRule(
            id: "dev.xcode.cache",
            title: "Xcode Cache",
            tool: "Xcode",
            systemImage: "hammer",
            explanation: "Downloaded and generated files Xcode keeps to work faster. Xcode recreates them as needed.",
            safety: .safe,
            location: .folders(["Library/Caches/com.apple.dt.Xcode"]),
            appBundleIDs: [xcode]
        ),
        CleanupRule(
            id: "dev.xcode.previews",
            title: "SwiftUI Previews",
            tool: "Xcode",
            systemImage: "rectangle.on.rectangle",
            explanation: "Simulator devices and builds Xcode made for SwiftUI previews. Xcode makes them again the next time you show a preview.",
            safety: .safe,
            location: .folders(["Library/Developer/Xcode/UserData/Previews"]),
            appBundleIDs: [xcode]
        ),
        CleanupRule(
            id: "dev.xcode.deviceSupport",
            title: "Device Support Files",
            tool: "Xcode",
            systemImage: "iphone.gen3",
            explanation: "Debugging symbols Xcode copied from devices you've connected, one folder per OS version. Xcode copies them again the next time you connect a device with that version, which can take several minutes.",
            safety: .review,
            location: .inside([
                "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport",
                "Library/Developer/Xcode/tvOS DeviceSupport", "Library/Developer/Xcode/visionOS DeviceSupport",
            ]),
            kinds: [.directory],
            appBundleIDs: [xcode]
        ),
        CleanupRule(
            id: "dev.xcode.archives",
            title: "Archives",
            tool: "Xcode",
            systemImage: "archivebox",
            explanation: "App builds you archived for distribution. You need an archive to symbolicate crash reports from that version, and it can't be recreated exactly.",
            safety: .caution,
            location: .inside(["Library/Developer/Xcode/Archives"], depth: 2),
            kinds: [.package, .directory],
            extensions: ["xcarchive"],
            appBundleIDs: [xcode]
        ),
        CleanupRule(
            id: "dev.simulator.caches",
            title: "Simulator Caches",
            tool: "Simulator",
            systemImage: "ipad.and.iphone",
            explanation: "Caches the iOS Simulator uses to start devices faster. They're rebuilt the next time a simulator starts.",
            safety: .safe,
            location: .folders(["Library/Developer/CoreSimulator/Caches"]),
            appBundleIDs: [xcode, "com.apple.iphonesimulator"]
        ),
        // Swift and Apple package managers
        CleanupRule(
            id: "dev.swiftpm.cache",
            title: "Swift Package Cache",
            tool: "Swift Package Manager",
            systemImage: "shippingbox",
            explanation: "Packages Swift Package Manager downloaded. They're downloaded again when a project needs them.",
            safety: .safe,
            location: .folders(["Library/Caches/org.swift.swiftpm"])
        ),
        CleanupRule(
            id: "dev.swiftpm.build",
            title: "Swift Package Build Folders",
            tool: "Swift Package Manager",
            systemImage: "shippingbox",
            explanation: "“.build” folders next to a Package.swift file, holding build products. They're rebuilt the next time you build the package.",
            safety: .safe,
            location: .project(folderName: ".build", markers: ["Package.swift"])
        ),
        CleanupRule(
            id: "dev.cocoapods.cache",
            title: "CocoaPods Cache",
            tool: "CocoaPods",
            systemImage: "shippingbox",
            explanation: "Pods CocoaPods downloaded. They're downloaded again the next time you run pod install.",
            safety: .safe,
            location: .folders(["Library/Caches/CocoaPods"])
        ),
        CleanupRule(
            id: "dev.cocoapods.pods",
            title: "Pods Folders",
            tool: "CocoaPods",
            systemImage: "shippingbox",
            explanation: "Installed pods next to a Podfile. Run pod install to get them back. If the project has no Podfile.lock, you may get newer versions.",
            safety: .review,
            location: .project(folderName: "Pods", markers: ["Podfile"])
        ),
        CleanupRule(
            id: "dev.carthage.cache",
            title: "Carthage Cache",
            tool: "Carthage",
            systemImage: "shippingbox",
            explanation: "Dependencies Carthage downloaded. They're downloaded again when needed.",
            safety: .safe,
            location: .folders(["Library/Caches/org.carthage.CarthageKit"])
        ),
        // Flutter and Dart
        CleanupRule(
            id: "dev.flutter.pubCache",
            title: "Pub Cache",
            tool: "Flutter & Dart",
            systemImage: "bird",
            explanation: "Packages Flutter and Dart downloaded for all projects. They're downloaded again when you run flutter pub get. Tools you installed with dart pub global activate need activating again.",
            safety: .review,
            location: .folders([".pub-cache"])
        ),
        CleanupRule(
            id: "dev.flutter.build",
            title: "Flutter Build Folders",
            tool: "Flutter & Dart",
            systemImage: "bird",
            explanation: "“build” folders next to a pubspec.yaml file, holding build products. They're rebuilt the next time you build the app.",
            safety: .safe,
            location: .project(folderName: "build", markers: ["pubspec.yaml"])
        ),
        CleanupRule(
            id: "dev.flutter.dartTool",
            title: "Dart Tool Folders",
            tool: "Flutter & Dart",
            systemImage: "bird",
            explanation: "“.dart_tool” folders next to a pubspec.yaml file, holding generated files and package settings. Run flutter pub get to recreate them.",
            safety: .safe,
            location: .project(folderName: ".dart_tool", markers: ["pubspec.yaml"])
        ),
        // Node
        CleanupRule(
            id: "dev.node.modules",
            title: "node_modules Folders",
            tool: "Node.js",
            systemImage: "curlybraces",
            explanation: "Installed packages next to a package.json file. Run npm install (or yarn or pnpm) to get them back. Without a lock file you may get newer versions.",
            safety: .review,
            location: .project(folderName: "node_modules", markers: ["package.json"])
        ),
        CleanupRule(
            id: "dev.node.npmCache",
            title: "npm Cache",
            tool: "Node.js",
            systemImage: "curlybraces",
            explanation: "Packages npm downloaded. They're downloaded again when needed.",
            safety: .safe,
            location: .folders([".npm/_cacache"])
        ),
        CleanupRule(
            id: "dev.node.yarnCache",
            title: "Yarn Cache",
            tool: "Node.js",
            systemImage: "curlybraces",
            explanation: "Packages Yarn downloaded. They're downloaded again when needed.",
            safety: .safe,
            location: .folders(["Library/Caches/Yarn"])
        ),
        CleanupRule(
            id: "dev.node.pnpmStore",
            title: "pnpm Store",
            tool: "Node.js",
            systemImage: "curlybraces",
            explanation: "Packages pnpm keeps for all projects. Projects installed with pnpm link to these files, so run pnpm install in those projects afterward.",
            safety: .review,
            location: .folders(["Library/pnpm/store"])
        ),
        // Gradle and Android
        CleanupRule(
            id: "dev.gradle.caches",
            title: "Gradle Caches",
            tool: "Gradle & Android",
            systemImage: "cube",
            explanation: "Dependencies and build caches Gradle downloaded or made. They're downloaded or rebuilt the next time you build, which takes longer the first time.",
            safety: .safe,
            location: .folders([".gradle/caches"]),
            appBundleIDs: [androidStudio]
        ),
        CleanupRule(
            id: "dev.gradle.wrapper",
            title: "Gradle Versions",
            tool: "Gradle & Android",
            systemImage: "cube",
            explanation: "Copies of Gradle downloaded by projects' Gradle wrappers. Each is downloaded again when a project that uses it is built.",
            safety: .review,
            location: .folders([".gradle/wrapper/dists"]),
            appBundleIDs: [androidStudio]
        ),
        CleanupRule(
            id: "dev.gradle.build",
            title: "Gradle Build Folders",
            tool: "Gradle & Android",
            systemImage: "cube",
            explanation: "“build” folders next to a Gradle build file, holding build products. They're rebuilt the next time you build.",
            safety: .safe,
            location: .project(folderName: "build", markers: ["build.gradle", "build.gradle.kts"]),
            appBundleIDs: [androidStudio]
        ),
        CleanupRule(
            id: "dev.gradle.projectCache",
            title: "Gradle Project Caches",
            tool: "Gradle & Android",
            systemImage: "cube",
            explanation: "“.gradle” folders inside projects, holding Gradle's caches for that project. They're recreated the next time you build.",
            safety: .safe,
            location: .project(folderName: ".gradle", markers: ["settings.gradle", "settings.gradle.kts", "build.gradle", "build.gradle.kts"]),
            appBundleIDs: [androidStudio]
        ),
        // Homebrew
        CleanupRule(
            id: "dev.homebrew.cache",
            title: "Homebrew Downloads",
            tool: "Homebrew",
            systemImage: "mug",
            explanation: "Downloads Homebrew keeps after installing or upgrading packages. Installed packages don't need them.",
            safety: .safe,
            location: .folders(["Library/Caches/Homebrew"])
        ),
        // Other languages
        CleanupRule(
            id: "dev.rust.target",
            title: "Rust Build Folders",
            tool: "Rust",
            systemImage: "gearshape.2",
            explanation: "“target” folders next to a Cargo.toml file, holding build products. They're rebuilt the next time you build.",
            safety: .safe,
            location: .project(folderName: "target", markers: ["Cargo.toml"])
        ),
        CleanupRule(
            id: "dev.rust.registry",
            title: "Cargo Download Cache",
            tool: "Rust",
            systemImage: "gearshape.2",
            explanation: "Crate archives Cargo downloaded. They're downloaded again when needed.",
            safety: .safe,
            location: .folders([".cargo/registry/cache"])
        ),
        CleanupRule(
            id: "dev.python.pip",
            title: "pip Cache",
            tool: "Python",
            systemImage: "chevron.left.forwardslash.chevron.right",
            explanation: "Packages pip downloaded or built. They're downloaded again when needed.",
            safety: .safe,
            location: .folders(["Library/Caches/pip"])
        ),
        CleanupRule(
            id: "dev.go.buildCache",
            title: "Go Build Cache",
            tool: "Go",
            systemImage: "chevron.left.forwardslash.chevron.right",
            explanation: "Compiled packages Go keeps to build faster. Go rebuilds them as needed.",
            safety: .safe,
            location: .folders(["Library/Caches/go-build"])
        ),
    ]

    static let xcode = "com.apple.dt.Xcode"
    static let androidStudio = "com.google.android.studio"
}

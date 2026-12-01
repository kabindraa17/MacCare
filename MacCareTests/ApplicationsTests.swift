import Foundation
import Testing
@testable import MacCare

/// Reports apps as installed by bundle identifier.
@MainActor
final class FakeApplicationLookup: ApplicationLookup {
    var installed: Set<String>
    private(set) var queries: [String] = []

    init(_ installed: Set<String> = []) { self.installed = installed }

    func isInstalled(bundleIdentifier: String) -> Bool {
        queries.append(bundleIdentifier)
        return installed.contains(bundleIdentifier)
    }
}

/// Creates a minimal app bundle with an Info.plist.
@discardableResult
private func makeApp(
    _ tmp: TemporaryDirectory,
    _ relativePath: String,
    id: String?,
    name: String? = nil,
    version: String = "1.0",
    appStore: Bool = false
) throws -> URL {
    let app = try tmp.makeDirectory(relativePath)
    var info: [String: Any] = ["CFBundleShortVersionString": version]
    if let id { info["CFBundleIdentifier"] = id }
    if let name { info["CFBundleName"] = name }
    let contents = app.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    try (info as NSDictionary).write(to: contents.appending(path: "Info.plist"))
    try tmp.makeFile("\(relativePath)/Contents/MacOS/binary", size: 50_000)
    if appStore { try tmp.makeFile("\(relativePath)/Contents/_MASReceipt/receipt", size: 100) }
    return app
}

@Suite("Bundle identifiers")
struct BundleIdentifierTests {
    @Test("Recognizes names shaped like bundle identifiers", arguments: [
        ("com.example.App", true),
        ("org.mozilla.firefox", true),
        ("com.example.App.Helper-2", true),
        ("com.example", false),
        ("Google", false),
        ("com.example.My App", false),
        ("1com.example.app", false),
        ("com..app", false),
    ])
    func shape(name: String, expected: Bool) {
        #expect(BundleIdentifier.looksLikeBundleIdentifier(name) == expected)
    }

    @Test("Shorter forms and developer prefix")
    func parts() {
        #expect(BundleIdentifier.candidates(for: "com.example.App.Share.Ext") == ["com.example.App.Share.Ext", "com.example.App.Share", "com.example.App"])
        #expect(BundleIdentifier.vendor(of: "com.Example.App") == "com.example")
        #expect(BundleIdentifier.vendor(of: "com.example") == nil)
    }
}

@Suite("Application inventory")
struct ApplicationInventoryTests {
    @Test("Finds apps in a folder and in ordinary folders inside it, with their details")
    func listsApps() async throws {
        let tmp = try TemporaryDirectory()
        try makeApp(tmp, "Applications/Editor.app", id: "com.example.Editor", name: "EditorPro", version: "2.1", appStore: true)
        try makeApp(tmp, "Applications/Utilities/Tool.app", id: "com.example.Tool")
        try makeApp(tmp, "Applications/Vendor Suite/Suite.app", id: "com.vendor.Suite")
        try makeApp(tmp, "Applications/Broken.app", id: nil)
        try makeApp(tmp, "Applications/Editor.app/Contents/Helpers/Inner.app", id: "com.example.Inner")
        try tmp.makeFile("Applications/readme.txt", size: 10)

        let listing = await ApplicationInventory().applications(in: [tmp.path("Applications"), tmp.path("Missing")])
        #expect(listing.apps.map(\.name) == ["Broken", "Editor", "Suite", "Tool"], "Sorted by name, helpers inside apps aren't listed")
        #expect(listing.unreadableFolders.isEmpty, "A folder that doesn't exist isn't an error")

        let editor = try #require(listing.apps.first { $0.name == "Editor" })
        #expect(editor.bundleIdentifier == "com.example.Editor")
        #expect(editor.version == "2.1")
        #expect(editor.isFromAppStore)
        #expect(editor.folderNames == ["Editor", "EditorPro"])
        #expect(editor.fileIdentifier != nil)
        #expect(!editor.isAppleApp)

        let item = editor.selectedItem(allocatedSize: 1_000)
        #expect(item.kind == .package && item.category == .applications && item.isSizeKnown)
        #expect(!editor.selectedItem(allocatedSize: nil).isSizeKnown)
    }

    @Test("Finds an app's support files by identifier and by name, and leaves others alone")
    func supportFiles() async throws {
        let tmp = try TemporaryDirectory()
        let app = try makeApp(tmp, "Applications/Editor.app", id: "com.example.Editor")
        let library = try tmp.makeDirectory("home/Library")
        try tmp.makeFile("home/Library/Caches/com.example.Editor/cache.db", size: 4_000)
        try tmp.makeFile("home/Library/Preferences/com.example.Editor.plist", size: 100)
        try tmp.makeFile("home/Library/Preferences/ByHost/com.example.Editor.1234-ABCD.plist", size: 100)
        try tmp.makeFile("home/Library/Preferences/com.example.EditorPlus.plist", size: 100)
        try tmp.makeFile("home/Library/Application Support/Editor/library.db", size: 9_000)
        try tmp.makeFile("home/Library/Saved Application State/com.example.Editor.savedState/window.data", size: 100)
        try tmp.makeFile("home/Library/Containers/com.example.Editor/Data/file", size: 100)
        try tmp.makeDirectory("home/Library/Group Containers/ABCDE12345.com.example.Editor")
        try tmp.makeFile("home/Library/LaunchAgents/com.example.Editor.helper.plist", size: 100)
        try tmp.makeFile("home/Library/Caches/com.example.Other/cache.db", size: 100)

        let installed = try #require(ApplicationInventory.readApp(at: app))
        let items = try await ApplicationInventory().supportFiles(for: installed, library: library)
        let byName = Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        #expect(items.count == 8)
        #expect(Set(byName.keys) == [
            "com.example.Editor", "com.example.Editor.plist", "com.example.Editor.1234-ABCD.plist", "Editor",
            "com.example.Editor.savedState", "ABCDE12345.com.example.Editor", "com.example.Editor.helper.plist",
        ])
        #expect(items.filter { $0.name == "com.example.Editor" }.map(\.fileKind).sorted { $0.rawValue < $1.rawValue } == [.caches, .containers])
        #expect(byName["Editor"]?.matchedByName == true)
        #expect(byName["Editor"]?.safety == .caution)
        #expect(byName["com.example.Editor.plist"]?.safety == .review)
        #expect(byName["com.example.Editor.helper.plist"]?.fileKind == .launchAgents)

        let container = try #require(items.first { $0.fileKind == .containers })
        #expect(container.allocatedSize == nil, "Containers macOS protects aren't measured")
        let cache = try #require(items.first { $0.fileKind == .caches })
        #expect((cache.allocatedSize ?? 0) >= 4_000)
        #expect(items.first?.name == "Editor", "Largest first")
        #expect(cache.selectedItem.identity.fileIdentifier == nil, "Support files are checked only for their kind")
    }

    @Test("Lists Library files named after bundle identifiers, skipping Apple's and excluded paths")
    func identifierFiles() async throws {
        let tmp = try TemporaryDirectory()
        let library = try tmp.makeDirectory("home/Library")
        try tmp.makeFile("home/Library/Caches/com.gone.App/cache.db", size: 2_000)
        try tmp.makeFile("home/Library/Preferences/com.gone.App.plist", size: 100)
        try tmp.makeFile("home/Library/HTTPStorages/com.gone.App.binarycookies", size: 100)
        try tmp.makeFile("home/Library/Caches/com.apple.Safari/cache.db", size: 100)
        try tmp.makeFile("home/Library/Caches/org.swift.swiftpm/cache", size: 100)
        try tmp.makeFile("home/Library/Caches/Homebrew/cache", size: 100)
        try tmp.makeFile("home/Library/Application Support/Some App/data", size: 100)
        try tmp.makeFile("home/Library/Preferences/loginwindow.plist", size: 100)

        let excluded: Set<String> = [library.appending(path: "Caches/org.swift.swiftpm").path]
        let files = try await ApplicationInventory().filesNamedByBundleIdentifier(library: library, excluding: excluded)
        #expect(Set(files.keys) == ["com.gone.App"])
        #expect(Set(files["com.gone.App"]?.map(\.fileKind) ?? []) == [.caches, .preferences, .httpStorage])
    }
}

@Suite("Applications view model")
@MainActor
struct ApplicationsViewModelTests {
    private func makeModel(
        _ tmp: TemporaryDirectory,
        lookup: FakeApplicationLookup = FakeApplicationLookup(),
        running: [String: String] = [:],
        roots: [URL]
    ) -> ApplicationsViewModel {
        let model = ApplicationsViewModel(
            inventory: ApplicationInventory(),
            lookup: lookup,
            runningApplications: FakeRunningApplications(running),
            sizer: FolderSizeCalculator(),
            homeDirectory: tmp.path("home"),
            applicationFolders: [tmp.path("Applications")]
        )
        model.grantedRoots = { roots }
        return model
    }

    @Test("Leftovers are files whose app isn't installed anywhere, by identifier or a shorter form of it")
    func leftoverOwnership() throws {
        let tmp = try TemporaryDirectory()
        let lookup = FakeApplicationLookup(["com.elsewhere.App"])
        let model = makeModel(tmp, lookup: lookup, roots: [])
        func items(_ name: String) -> [AppSupportItem] {
            [AppSupportItem(url: URL(filePath: "/L/Caches/\(name)"), fileKind: .caches, nodeKind: .directory, allocatedSize: 10, modificationDate: nil, matchedByName: false)]
        }
        let groups = model.leftoverGroups(from: [
            "com.gone.App": items("com.gone.App"),
            "com.elsewhere.App": items("com.elsewhere.App"),
            "com.elsewhere.App.ShareExtension": items("com.elsewhere.App.ShareExtension"),
            "com.unknown.Tool": [],
        ])
        #expect(groups.map(\.bundleIdentifier) == ["com.gone.App"])
        #expect(groups.first?.safety == .review)
        #expect(groups.first?.relatedAppName == nil)
    }

    @Test("Loads apps, checks access, and lists an app's files with Caution items unchecked")
    func loadAndSelect() async throws {
        let tmp = try TemporaryDirectory()
        try makeApp(tmp, "Applications/Editor.app", id: "com.example.Editor")
        try makeApp(tmp, "Applications/Safari.app", id: "com.apple.Safari")
        try tmp.makeFile("home/Library/Caches/com.example.Editor/cache.db", size: 4_000)
        try tmp.makeFile("home/Library/Application Support/com.example.Editor/data.db", size: 4_000)
        try tmp.makeFile("home/Library/Caches/com.example.Retired/cache.db", size: 4_000)
        try tmp.makeFile("home/Library/Caches/com.gone.App/cache.db", size: 4_000)

        let model = makeModel(tmp, running: ["com.example.Editor": "Editor"], roots: [tmp.url])
        await model.load()
        #expect(model.appsState == .loaded)
        #expect(model.access == .init(appsFolderGranted: true, libraryGranted: true))
        #expect(model.apps.map(\.name) == ["Editor", "Safari"])
        await model.waitForSizes()
        #expect(model.sizes.count == 2)

        let editor = try #require(model.apps.first { $0.name == "Editor" })
        let safari = try #require(model.apps.first { $0.name == "Safari" })
        #expect(model.uninstallBlocker(for: safari)?.contains("comes with macOS") == true)
        #expect(model.uninstallBlocker(for: editor)?.contains("Quit it first") == true)

        model.selectedAppID = editor.id
        await model.waitForSupportFiles()
        #expect(model.supportItems.count == 2)
        #expect(model.checkedSupportItems.map(\.fileKind) == [.caches], "App data is rated Caution and starts unchecked")
        let uninstall = model.uninstallItems(for: editor)
        #expect(uninstall.first?.path == editor.path)
        #expect(uninstall.count == 2)

        model.loadLeftovers()
        await model.waitForLeftovers()
        #expect(model.leftovers.map(\.bundleIdentifier).sorted() == ["com.example.Retired", "com.gone.App"])
        let retired = try #require(model.leftovers.first { $0.bundleIdentifier == "com.example.Retired" })
        #expect(retired.relatedAppName == "Editor", "Shares a developer with an installed app")
        #expect(retired.safety == .caution)

        let advice = model.advice(for: uninstall + retired.items.map(\.selectedItem))
        #expect(advice.notes.contains { $0.contains("“Editor” is open") })
        #expect(advice.notes.contains { $0.contains("share a developer with “Editor”") })
        #expect(advice.explainedPaths.count == 3)
        let plan = CleanupPlan(selection: uninstall, source: .applications, advice: advice)
        #expect(!plan.warnings(homeDirectory: tmp.path("home")).contains { $0.contains("stay behind") }, "Uninstalling isn't warned about leaving files")

        model.itemsWereRemoved([editor.path, retired.items[0].path])
        #expect(model.apps.map(\.name) == ["Safari"])
        #expect(model.selectedAppID == nil)
        #expect(model.leftovers.map(\.bundleIdentifier) == ["com.gone.App"])
    }

    @Test("Without granted folders, apps can be listed but not removed, and Library isn't searched")
    func withoutAccess() async throws {
        let tmp = try TemporaryDirectory()
        try makeApp(tmp, "Applications/Editor.app", id: "com.example.Editor")
        let model = makeModel(tmp, roots: [])
        await model.load()
        #expect(model.access == .init(appsFolderGranted: false, libraryGranted: false))
        let editor = try #require(model.apps.first)
        #expect(model.uninstallBlocker(for: editor)?.contains("access") == true)

        model.selectedAppID = editor.id
        #expect(model.supportItems.isEmpty)
        model.loadLeftovers()
        #expect(model.leftoversState == .loaded)
        #expect(model.leftovers.isEmpty)
    }

    @Test("Uninstalling moves the app and its checked files to the Trash, and nothing else")
    func uninstall() async throws {
        let tmp = try TemporaryDirectory()
        let root = tmp.url.resolvingSymlinksInPath()
        try makeApp(tmp, "Applications/Editor.app", id: "com.example.Editor")
        try tmp.makeFile("home/Library/Caches/com.example.Editor/cache.db", size: 4_000)
        try tmp.makeFile("home/Library/Application Support/com.example.Editor/data.db", size: 4_000)

        let model = ApplicationsViewModel(
            inventory: ApplicationInventory(),
            lookup: FakeApplicationLookup(),
            runningApplications: FakeRunningApplications(),
            sizer: FolderSizeCalculator(),
            homeDirectory: root.appending(path: "home"),
            applicationFolders: [root.appending(path: "Applications")]
        )
        model.grantedRoots = { [root] }
        await model.load()
        let editor = try #require(model.apps.first)
        #expect(model.uninstallBlocker(for: editor) == nil)
        model.selectedAppID = editor.id
        await model.waitForSupportFiles()

        let history = InMemoryHistory()
        let engine = SafeCleanupEngine(
            trash: FakeTrash(trashDirectory: root.appending(path: "FakeTrash")),
            policy: PathSafetyPolicy(homeDirectory: root.appending(path: "home"), protectedPrefixes: []),
            history: history,
            access: FixedLocationAccess(root: root)
        )
        let operations = FileOperationsModel(
            source: .applications, actions: RecordingFileActions(), engine: engine,
            metadataReader: FileMetadataService(), sizer: FolderSizeCalculator(), errors: ErrorCenter()
        )
        operations.adviser = { model.advice(for: $0) }
        operations.onItemsTrashed = { model.itemsWereRemoved($0) }
        operations.reviewTrash(model.uninstallItems(for: editor))
        operations.confirmCleanup()
        await operations.waitForCleanup()

        let records = await history.records
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.status == .trashed && $0.source == .applications })
        #expect(!FileManager.default.fileExists(atPath: editor.path))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "home/Library/Caches/com.example.Editor").path))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "home/Library/Application Support/com.example.Editor").path), "Unchecked app data stays")
        #expect(model.apps.isEmpty)
    }
}

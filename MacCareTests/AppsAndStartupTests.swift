import Foundation
import Testing
@testable import MacCare

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let day: TimeInterval = 86_400

private func installed(
    _ name: String, id: String? = nil, lastUsed: Date? = nil, added: Date? = nil, path: String? = nil
) -> InstalledApp {
    InstalledApp(
        url: URL(filePath: path ?? "/Applications/\(name).app", directoryHint: .isDirectory),
        name: name, bundleIdentifier: id, version: "1.0", alternateNames: [], isFromAppStore: false,
        fileIdentifier: nil, lastUsedDate: lastUsed, addedDate: added
    )
}

/// Writes a minimal app bundle.
@discardableResult
private func writeApp(_ tmp: TemporaryDirectory, _ path: String, id: String) throws -> URL {
    let app = try tmp.makeDirectory(path)
    let info: NSDictionary = ["CFBundleIdentifier": id, "CFBundleName": app.deletingPathExtension().lastPathComponent]
    try tmp.makeDirectory(path + "/Contents")
    try info.write(to: app.appending(path: "Contents/Info.plist"))
    return app
}

private func writePlist(_ tmp: TemporaryDirectory, _ path: String, _ plist: NSDictionary) throws {
    let url = tmp.path(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try plist.write(to: url)
}

// MARK: - Unused apps

@Suite("Unused apps")
struct UnusedAppTests {
    @Test func countsFromTheLastTimeTheAppWasOpened() {
        #expect(installed("Old", lastUsed: now.addingTimeInterval(-200 * day)).isUnused(forDays: 180, now: now))
        #expect(!installed("Recent", lastUsed: now.addingTimeInterval(-10 * day)).isUnused(forDays: 180, now: now))
    }

    @Test func aNewAppThatWasNeverOpenedIsntUnused() {
        #expect(!installed("New", added: now.addingTimeInterval(-5 * day)).isUnused(forDays: 90, now: now))
        #expect(installed("Forgotten", added: now.addingTimeInterval(-400 * day)).isUnused(forDays: 365, now: now))
        #expect(installed("NoRecord").isUnused(forDays: 90, now: now), "With no record at all, it's listed")
    }

    @Test func appsThatComeWithMacOSAreNeverUnused() {
        #expect(!installed("Chess", id: "com.apple.Chess", lastUsed: .distantPast).isUnused(forDays: 90, now: now))
    }

    @Test func describesWhenItWasOpened() {
        #expect(installed("A", lastUsed: now.addingTimeInterval(-200 * day)).usageDescription(now: now).hasPrefix("Last opened "))
        #expect(installed("B", added: now.addingTimeInterval(-200 * day)).usageDescription(now: now).hasPrefix("Not opened since it was added "))
        #expect(installed("C").usageDescription(now: now) == "No record of being opened")
    }

    @Test func filtersHaveTheirPeriods() {
        #expect(AppUsageFilter.all.days == nil)
        #expect(AppUsageFilter.notOpenedIn3Months.days == 90)
        #expect(AppUsageFilter.notOpenedIn6Months.days == 180)
        #expect(AppUsageFilter.notOpenedInAYear.days == 365)
    }
}

// MARK: - Startup items

@Suite("Startup item")
struct StartupItemTests {
    private let apps = [
        installed("Chrome", id: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
        installed("Dropbox", id: "com.getdropbox.dropbox", path: "/Applications/Dropbox.app"),
        installed("Safari", id: "com.apple.Safari"),
    ]

    private func item(_ plist: [String: Any], scope: StartupItem.Scope = .user, appURL: URL? = nil, state: StartupItem.ProgramState = .present) -> StartupItem {
        StartupItem.launchItem(
            plist: plist, url: URL(filePath: "/Users/test/Library/LaunchAgents/agent.plist"), scope: scope,
            appURL: appURL, apps: apps, stateOf: { _ in state }
        )
    }

    @Test func readsALaunchAgent() {
        let agent = item([
            "Label": "com.google.keystone.agent",
            "ProgramArguments": ["/Users/test/Library/Google/Keystone/agent", "-run"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
        ])
        #expect(agent.label == "com.google.keystone.agent")
        #expect(agent.programPath == "/Users/test/Library/Google/Keystone/agent")
        #expect(agent.runsAtLoad)
        #expect(agent.keepsRunning, "A KeepAlive dictionary keeps it running")
        #expect(!agent.isDisabled)
        #expect(agent.ownerName == "Chrome", "Same developer as com.google.Chrome")
        #expect(agent.ownerMatch == .developer, "It may be another Google app, such as the updater")
        #expect(agent.canMoveToTrash)
    }

    @Test func aProgramInsideAnAppBelongsToIt() {
        let agent = item(["Label": "helper", "Program": "/Applications/Dropbox.app/Contents/MacOS/helper"], scope: .allUsers)
        #expect(agent.ownerName == "Dropbox")
        #expect(agent.ownerMatch == .insideApp)
        #expect(!agent.canMoveToTrash, "Only items in your own Library folder can be moved")
    }

    @Test func anAgentInsideAnAppStartsTheAppsProgram() {
        let appURL = URL(filePath: "/Applications/Dropbox.app", directoryHint: .isDirectory)
        let agent = item(["Label": "com.getdropbox.dropbox.helper", "BundleProgram": "Contents/MacOS/helper"], scope: .app, appURL: appURL)
        #expect(agent.programPath == "/Applications/Dropbox.app/Contents/MacOS/helper")
        #expect(agent.ownerName == "Dropbox")
        #expect(agent.ownerMatch == .insideApp)
    }

    @Test func aMissingProgramIsBroken() {
        let agent = item(["Label": "com.gone.updater", "Program": "/Applications/Gone.app/Contents/MacOS/updater"], state: .missing)
        #expect(agent.isBroken)
        #expect(agent.ownerName == nil, "No installed app matches")
    }

    @Test func fallsBackToTheFileNameAndNoProgram() {
        let agent = item(["Disabled": true, "KeepAlive": true])
        #expect(agent.label == "agent")
        #expect(agent.programPath == nil)
        #expect(agent.programState == .unknown)
        #expect(agent.isDisabled)
        #expect(agent.keepsRunning)
    }

    @Test func aLabelNamedAfterTheAppBelongsToIt() {
        let agent = item(["Label": "com.getdropbox.dropbox.sync", "Program": "/Users/test/bin/sync"])
        #expect(agent.ownerName == "Dropbox")
        #expect(agent.ownerMatch == .label)
    }

    @Test func appleAppsDontClaimItems() {
        #expect(StartupItem.owner(label: "com.apple.something", programPath: nil, appURL: nil, apps: apps) == nil)
    }

    @Test func checksProgramsWithoutGuessing() throws {
        let tmp = try TemporaryDirectory()
        let program = try tmp.makeFile("bin/tool", size: 10)
        #expect(StartupItemInventory.programState(program.path) == .present)
        #expect(StartupItemInventory.programState(tmp.path("bin/gone").path) == .missing)
        #expect(StartupItemInventory.programState("relative/tool") == .unknown)
    }
}

@Suite("Startup item inventory")
struct StartupItemInventoryTests {
    @Test func findsItemsInEveryPlace() async throws {
        let tmp = try TemporaryDirectory()
        let program = try tmp.makeFile("bin/sync", size: 10)
        try writePlist(tmp, "home/Library/LaunchAgents/com.example.sync.plist", ["Label": "com.example.sync", "Program": program.path, "RunAtLoad": true])
        try writePlist(tmp, "home/Library/LaunchAgents/com.gone.updater.plist", ["Label": "com.gone.updater", "Program": tmp.path("bin/updater").path])
        try writePlist(tmp, "home/Library/LaunchAgents/com.apple.private.plist", ["Label": "com.apple.private", "Program": "/usr/bin/true"])
        try writePlist(tmp, "Library/LaunchDaemons/com.example.daemon.plist", ["Label": "com.example.daemon", "Program": program.path])
        try tmp.makeFile("home/Library/LaunchAgents/notes.txt", size: 5)

        let appURL = try writeApp(tmp, "Applications/Sync.app", id: "com.example.Sync")
        try writePlist(tmp, "Applications/Sync.app/Contents/Library/LaunchAgents/com.example.Sync.agent.plist", ["Label": "com.example.Sync.agent", "BundleProgram": "Contents/MacOS/agent"])
        try writeApp(tmp, "Applications/Sync.app/Contents/Library/LoginItems/Sync Helper.app", id: "com.example.Sync.helper")
        let app = try #require(ApplicationInventory.readApp(at: appURL))

        let inventory = StartupItemInventory(systemFolders: [
            (tmp.path("Library/LaunchAgents"), .allUsers),
            (tmp.path("Library/LaunchDaemons"), .system),
        ])
        let listing = await inventory.startupItems(home: tmp.path("home"), apps: [app])

        let labels = Set(listing.items.map(\.label))
        #expect(labels == ["com.example.sync", "com.gone.updater", "com.example.daemon", "com.example.Sync.agent", "com.example.Sync.helper"])
        #expect(!labels.contains("com.apple.private"), "Parts of macOS aren't listed")
        #expect(listing.unreadableFolders.isEmpty, "Missing folders aren't errors")

        let byLabel = Dictionary(uniqueKeysWithValues: listing.items.map { ($0.label, $0) })
        #expect(byLabel["com.example.sync"]?.scope == .user)
        #expect(byLabel["com.example.sync"]?.programState == .present)
        #expect(byLabel["com.gone.updater"]?.isBroken == true)
        #expect(byLabel["com.example.daemon"]?.scope == .system)
        #expect(byLabel["com.example.Sync.agent"]?.scope == .app)
        #expect(byLabel["com.example.Sync.agent"]?.ownerName == "Sync")
        #expect(byLabel["com.example.Sync.agent"]?.programState == .missing, "The test app has no program")
        #expect(byLabel["com.example.Sync.helper"]?.ownerName == "Sync")
        #expect(byLabel["com.example.Sync.helper"]?.runsAtLoad == true)
    }

    @Test func reportsFoldersItCantRead() async throws {
        let tmp = try TemporaryDirectory()
        let locked = try tmp.makeDirectory("Library/LaunchAgents")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let listing = await StartupItemInventory(systemFolders: [(locked, .allUsers)]).startupItems(home: tmp.path("home"), apps: [])
        #expect(listing.unreadableFolders == [locked.path])
    }
}

// MARK: - In the Applications screen

/// Returns a fixed listing instead of reading the disk.
private actor FixedStartupItems: StartupItemFinding {
    let listing: StartupListing
    init(_ listing: StartupListing) { self.listing = listing }
    func startupItems(home: URL, apps: [InstalledApp]) -> StartupListing { listing }
}

@Suite("Applications screen")
@MainActor
struct AppsAndStartupModelTests {
    private func makeModel(_ tmp: TemporaryDirectory, startup: StartupListing = StartupListing(items: [], unreadableFolders: [])) -> ApplicationsViewModel {
        let model = ApplicationsViewModel(
            inventory: ApplicationInventory(),
            lookup: FakeApplicationLookup(),
            runningApplications: FakeRunningApplications(),
            sizer: FolderSizeCalculator(),
            startupFinder: FixedStartupItems(startup),
            homeDirectory: tmp.path("home"),
            applicationFolders: [tmp.path("Applications")]
        )
        model.grantedRoots = { [tmp.url] }
        return model
    }

    @Test func unusedFilterNeedsARecordOfUse() async throws {
        let tmp = try TemporaryDirectory()
        try writeApp(tmp, "Applications/Editor.app", id: "com.example.Editor")
        let model = makeModel(tmp)
        await model.load()

        // A fresh test app has no Spotlight record, like a Mac with Spotlight turned off.
        #expect(!model.isUsageRecorded)
        model.usageFilter = .notOpenedIn6Months
        #expect(model.visibleApps.isEmpty, "Without a record, no app is called unused")
        #expect(model.unusedApps(.notOpenedIn6Months).isEmpty)

        model.usageFilter = .all
        #expect(model.visibleApps.map(\.name) == ["Editor"])
    }

    @Test func showingUnusedAppsFromTheDashboard() async throws {
        let tmp = try TemporaryDirectory()
        let model = makeModel(tmp)
        model.mode = .leftovers
        model.searchText = "x"
        model.showUnusedApps()
        #expect(model.mode == .installed)
        #expect(model.usageFilter == .notOpenedIn6Months)
        #expect(model.searchText.isEmpty)
    }

    @Test func loadsAndGroupsStartupItems() async throws {
        let tmp = try TemporaryDirectory()
        func item(_ label: String, _ scope: StartupItem.Scope, broken: Bool = false) -> StartupItem {
            StartupItem(
                url: tmp.path("\(label).plist"), label: label, scope: scope, programPath: "/bin/\(label)",
                programState: broken ? .missing : .present, runsAtLoad: true, keepsRunning: false, isDisabled: false,
                ownerName: nil, ownerMatch: nil, modificationDate: nil
            )
        }
        let model = makeModel(tmp, startup: StartupListing(
            items: [item("sync", .user), item("updater", .user, broken: true), item("daemon", .system)],
            unreadableFolders: ["/Library/LaunchDaemons"]
        ))

        model.loadStartupItems()
        await model.waitForStartupItems()
        #expect(model.startupState == .loaded)
        #expect(model.startupGroups.map(\.scope) == [.user, .system])
        #expect(model.brokenStartupItems.map(\.label) == ["updater"])
        #expect(model.startupUnreadableFolders == ["/Library/LaunchDaemons"])

        model.searchText = "daemon"
        #expect(model.startupGroups.flatMap(\.items).map(\.label) == ["daemon"])

        let advice = model.advice(for: [item("sync", .user).selectedItem])
        #expect(advice.notes.contains("Background tasks stop after you log out or restart."))
    }

    @Test func itemsLeaveTheListWhenTrashedOrUninstalled() async throws {
        let tmp = try TemporaryDirectory()
        func item(_ path: String) -> StartupItem {
            StartupItem(
                url: URL(filePath: path), label: (path as NSString).lastPathComponent, scope: .user, programPath: nil,
                programState: .unknown, runsAtLoad: true, keepsRunning: false, isDisabled: false,
                ownerName: nil, ownerMatch: nil, modificationDate: nil
            )
        }
        let model = makeModel(tmp, startup: StartupListing(items: [
            item("/Users/test/Library/LaunchAgents/sync.plist"),
            item("/Applications/Sync.app/Contents/Library/LoginItems/Helper.app"),
            item("/Users/test/Library/LaunchAgents/keep.plist"),
        ], unreadableFolders: []))
        model.loadStartupItems()
        await model.waitForStartupItems()

        model.itemsWereRemoved(["/Users/test/Library/LaunchAgents/sync.plist", "/Applications/Sync.app"])
        #expect(model.startupItems.map(\.label) == ["keep.plist"], "A trashed agent and the helper inside an uninstalled app are gone")
    }
}

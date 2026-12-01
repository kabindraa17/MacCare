import Foundation
import Testing
@testable import MacCare

// MARK: - Fixtures

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)

private func file(_ name: String, _ size: Int64 = 1_000, flags: FileNode.Flags = []) -> FileNode {
    .leaf(name: name, kind: .file, category: .other, flags: flags, logicalSize: size, allocatedSize: size, modificationDate: now)
}

private func folder(_ name: String, kind: FileNode.Kind = .directory, flags: FileNode.Flags = [], _ children: [FileNode]) -> FileNode {
    .container(name: name, kind: kind, category: .other, flags: flags, modificationDate: now, children: children.sorted(by: FileNode.largestFirst))
}

private func hidden(_ name: String, _ children: [FileNode]) -> FileNode {
    folder(name, flags: .hidden, children)
}

private func result(_ root: FileNode, at path: String) -> ScanResult {
    ScanResult(
        rootURL: URL(filePath: path, directoryHint: .isDirectory),
        root: root,
        startedAt: now,
        duration: .seconds(1),
        issues: [],
        totalIssueCount: 0,
        statistics: ScanStatistics(),
        options: ScanOptions()
    )
}

private func library() -> FileNode {
    folder("Library", [
        folder("Caches", [
            folder("com.example.Editor", [file("cache.db", 4_000)]),
            folder("com.apple.Safari", [file("Cache.db", 2_000)]),
            folder("com.apple.bird", [file("session.db", 9_000)]),
            folder("Homebrew", [file("wget.tar.gz", 3_000)]),
            folder("org.swift.swiftpm", [file("repo", 1_500)]),
            folder("EmptyCache", []),
        ]),
        folder("Logs", [
            file("install.log", 700),
            folder("DiagnosticReports", [
                file("Editor-2026-01-01.ips", 300),
                folder("Retired", [file("Old-2025-01-01.ips", 200)]),
            ]),
        ]),
        folder("Saved Application State", [
            folder("com.example.Editor.savedState", [file("windows.plist", 100)]),
        ]),
        folder("Developer", [
            folder("Xcode", [
                folder("DerivedData", [
                    folder("MyApp-abcdef", [file("Build.db", 50_000)]),
                    folder("ModuleCache.noindex", [file("x.pcm", 20_000)]),
                ]),
                folder("Archives", [
                    folder("2025-06-01", [
                        folder("MyApp 1.0.xcarchive", kind: .package, [file("Info.plist", 80_000)]),
                    ]),
                ]),
                folder("iOS DeviceSupport", [
                    folder("iPhone15,2 18.0 (22A3354)", [file("Symbols", 3_000_000)]),
                ]),
            ]),
        ]),
        // Projects inside Library belong to apps and must never be listed.
        folder("Application Support", [
            folder("Code", [file("package.json", 10), folder("node_modules", [file("lib.js", 7_000)])]),
        ]),
    ])
}

private func projects() -> FileNode {
    folder("Projects", [
        folder("web", [
            file("package.json", 10),
            folder("node_modules", [
                folder("left-pad", [
                    file("package.json", 10),
                    folder("node_modules", [file("inner.js", 500)]),
                ]),
                file("index.js", 6_000),
            ]),
            folder("src", [file("app.js", 100)]),
        ]),
        folder("flutter_app", [
            file("pubspec.yaml", 10),
            folder("build", [file("app.dill", 8_000)]),
            hidden(".dart_tool", [file("package_config.json", 900)]),
        ]),
        folder("notes", [
            // A folder named “build” without a build file is left alone.
            folder("build", [file("draft.txt", 5_000)]),
        ]),
        folder("android", [
            file("build.gradle.kts", 10),
            file("settings.gradle.kts", 10),
            folder("build", [file("app.apk", 12_000)]),
            hidden(".gradle", [file("cache.bin", 1_100)]),
        ]),
        folder("Tool.app", kind: .package, [
            file("package.json", 10),
            folder("node_modules", [file("bundled.js", 4_000)]),
        ]),
    ])
}

private func homeResult() -> ScanResult {
    result(folder("test", [
        library(),
        projects(),
        folder("Downloads", [file("Installer.dmg", 90_000), file("report.pdf", 4_000), file("Setup.pkg", 10_000)]),
        hidden(".gradle", [folder("caches", [file("modules.bin", 30_000)])]),
        hidden(".npm", [folder("_cacache", [file("index", 2_500)])]),
        hidden(".vscode", [folder("extensions", [folder("ext", [file("package.json", 10), folder("node_modules", [file("x.js", 3_000)])])])]),
    ]), at: "/Users/test")
}

private func report(_ module: RuleCleanupModule, _ result: ScanResult = homeResult()) throws -> RuleCleanupReport {
    try RuleCleanupReport.make(result: result, rules: module.rules, homeDirectory: home, claimedElsewhere: module.claimedElsewhere, now: now)
}

private func paths(_ report: RuleCleanupReport, rule: String) -> [String] {
    report.groups.first { $0.id == rule }?.items.map(\.path) ?? []
}

// MARK: - Junk

@Suite("Smart Junk Cleaner rules")
struct JunkRuleTests {
    @Test("Lists app caches, rates Apple caches for review, and leaves out sync caches, empty items and developer caches")
    func caches() throws {
        let junk = try report(.junk)
        #expect(paths(junk, rule: "junk.caches") == [
            "/Users/test/Library/Caches/com.example.Editor",
            "/Users/test/Library/Caches/com.apple.Safari",
        ])
        let safari = try #require(junk.items.first { $0.name == "com.apple.Safari" })
        #expect(safari.safety == .review)
        #expect(safari.note != nil)
        #expect(safari.appBundleIDs == ["com.apple.Safari"])
        let editor = try #require(junk.items.first { $0.name == "com.example.Editor" })
        #expect(editor.safety == .safe)
        #expect(editor.isHidden == false)
    }

    @Test("Logs, crash reports, installers and saved window state each have their own group")
    func otherGroups() throws {
        let junk = try report(.junk)
        #expect(paths(junk, rule: "junk.logs") == ["/Users/test/Library/Logs/install.log"])
        #expect(Set(paths(junk, rule: "junk.crashReports")) == [
            "/Users/test/Library/Logs/DiagnosticReports/Editor-2026-01-01.ips",
            "/Users/test/Library/Logs/DiagnosticReports/Retired/Old-2025-01-01.ips",
        ])
        #expect(paths(junk, rule: "junk.installers") == ["/Users/test/Downloads/Installer.dmg", "/Users/test/Downloads/Setup.pkg"])
        #expect(paths(junk, rule: "junk.savedState") == ["/Users/test/Library/Saved Application State/com.example.Editor.savedState"])
        #expect(junk.groups.map(\.totalBytes) == junk.groups.map(\.totalBytes).sorted(by: >), "Largest groups first")
        #expect(junk.unscannedLocations.isEmpty)
        #expect(junk.displayPath("/Users/test/Library/Caches") == "~/Library/Caches")
    }

    @Test("Locations outside the scan are reported, and nothing is guessed for them")
    func unscanned() throws {
        let projectsOnly = result(projects(), at: "/Users/test/Projects")
        let junk = try report(.junk, projectsOnly)
        #expect(junk.groups.isEmpty)
        #expect(junk.unscannedLocations.contains("Library/Caches"))
        #expect(junk.unscannedLocations.contains("Downloads"))
    }
}

// MARK: - Developer

@Suite("Developer Cleanup rules")
struct DeveloperRuleTests {
    @Test("Finds Xcode, tool caches and project folders with the right ratings")
    func findsDeveloperFiles() throws {
        let dev = try report(.developer)
        #expect(Set(paths(dev, rule: "dev.xcode.derivedData")) == [
            "/Users/test/Library/Developer/Xcode/DerivedData/MyApp-abcdef",
            "/Users/test/Library/Developer/Xcode/DerivedData/ModuleCache.noindex",
        ])
        #expect(paths(dev, rule: "dev.xcode.archives") == ["/Users/test/Library/Developer/Xcode/Archives/2025-06-01/MyApp 1.0.xcarchive"])
        #expect(dev.groups.first { $0.id == "dev.xcode.archives" }?.rule.safety == .caution)
        #expect(paths(dev, rule: "dev.xcode.deviceSupport").count == 1)
        #expect(paths(dev, rule: "dev.homebrew.cache") == ["/Users/test/Library/Caches/Homebrew"])
        #expect(paths(dev, rule: "dev.swiftpm.cache") == ["/Users/test/Library/Caches/org.swift.swiftpm"])
        #expect(paths(dev, rule: "dev.gradle.caches") == ["/Users/test/.gradle/caches"])
        #expect(paths(dev, rule: "dev.node.npmCache") == ["/Users/test/.npm/_cacache"])

        let derived = try #require(dev.items.first { $0.name == "MyApp-abcdef" })
        #expect(derived.appBundleIDs == [CleanupRuleSet.xcode])
    }

    @Test("Project folders need a marker file, and dependencies, packages, hidden folders and Library are never searched")
    func projectFolders() throws {
        let dev = try report(.developer)
        #expect(paths(dev, rule: "dev.node.modules") == ["/Users/test/Projects/web/node_modules"])
        #expect(paths(dev, rule: "dev.flutter.build") == ["/Users/test/Projects/flutter_app/build"])
        #expect(paths(dev, rule: "dev.flutter.dartTool") == ["/Users/test/Projects/flutter_app/.dart_tool"])
        #expect(paths(dev, rule: "dev.gradle.build") == ["/Users/test/Projects/android/build"])
        #expect(paths(dev, rule: "dev.gradle.projectCache") == ["/Users/test/Projects/android/.gradle"])

        let all = Set(dev.items.map(\.path))
        #expect(!all.contains("/Users/test/Projects/notes/build"))
        #expect(!all.contains { $0.contains("Application Support") })
        #expect(!all.contains { $0.contains(".vscode") })
        #expect(!all.contains { $0.contains("Tool.app") })
        #expect(!all.contains { $0.hasSuffix("left-pad/node_modules") })
    }

    @Test("Each item appears in one module only")
    func noOverlap() throws {
        let junk = Set(try report(.junk).items.map(\.path))
        let dev = Set(try report(.developer).items.map(\.path))
        #expect(junk.isDisjoint(with: dev))
        #expect(!junk.contains("/Users/test/Library/Caches/Homebrew"))
    }

    @Test("Project folders are found when only a projects folder is scanned, but not when Library is")
    func scanRoots() throws {
        let projectsOnly = try report(.developer, result(projects(), at: "/Users/test/Projects"))
        #expect(paths(projectsOnly, rule: "dev.node.modules") == ["/Users/test/Projects/web/node_modules"])
        #expect(projectsOnly.unscannedLocations.contains("Library/Developer/Xcode/DerivedData"))

        let libraryOnly = try report(.developer, result(library(), at: "/Users/test/Library"))
        #expect(!libraryOnly.items.contains { $0.ruleID == "dev.node.modules" })
        #expect(paths(libraryOnly, rule: "dev.homebrew.cache") == ["/Users/test/Library/Caches/Homebrew"])
    }

    @Test("Items inside another listed item are left out")
    func nestedItems() throws {
        // A home folder that's also a Gradle project: its “.gradle” folder is a project cache that
        // contains Gradle's global caches, which would otherwise be listed twice.
        let root = folder("test", [
            file("build.gradle", 10),
            hidden(".gradle", [folder("caches", [file("modules.bin", 30_000)]), file("other.bin", 500)]),
        ])
        let dev = try report(.developer, result(root, at: "/Users/test"))
        #expect(dev.items.map(\.path) == ["/Users/test/.gradle"])
        #expect(dev.totalBytes == 30_500)
    }
}

// MARK: - Advice and the view model

@Suite("Rule cleanup review")
@MainActor
struct RuleCleanupViewModelTests {
    @Test("Builds the report, warns about running apps and Caution items, and skips general Library warnings for explained items")
    func adviceAndRefresh() async throws {
        let running = FakeRunningApplications([CleanupRuleSet.xcode: "Xcode"])
        let model = RuleCleanupViewModel(module: .developer, homeDirectory: home, runningApplications: running)
        let sample = homeResult()
        await model.refresh(for: sample, now: now)
        let report = try #require(model.report(for: sample))
        #expect(!model.isWorking)

        let derived = try #require(report.items.first { $0.name == "MyApp-abcdef" })
        let archive = try #require(report.items.first { $0.ruleID == "dev.xcode.archives" })
        let gradle = try #require(report.items.first { $0.ruleID == "dev.gradle.caches" })
        #expect(model.runningAppName(for: derived) == "Xcode")
        #expect(model.runningAppName(for: gradle) == nil)

        let advice = model.advice(for: [derived.selectedItem, archive.selectedItem, gradle.selectedItem])
        #expect(advice.notes.contains { $0.contains("“Xcode” is running") })
        #expect(advice.notes.contains { $0.contains("rated Caution") })

        let plan = CleanupPlan(selection: [derived.selectedItem, gradle.selectedItem], source: .developerCleanup, advice: advice)
        let warnings = plan.warnings(homeDirectory: home)
        #expect(!warnings.contains { $0.contains("Library folder") }, "Rule-explained items skip the general Library warning")
        #expect(!warnings.contains { $0.contains("hidden") })
        #expect(warnings.contains { $0.contains("Xcode") })

        // Without advice, the same items get the general warnings.
        let unexplained = CleanupPlan(selection: [derived.selectedItem, gradle.selectedItem], source: .storageAnalyzer)
        #expect(unexplained.warnings(homeDirectory: home).contains { $0.contains("Library folder") })

        running.apps = [:]
        #expect(model.advice(for: [derived.selectedItem]).notes.isEmpty)
    }

    @Test("The report follows the scan: rebuilt after items move to the Trash, and never shown for another scan")
    func followsScan() async throws {
        let model = RuleCleanupViewModel(module: .junk, homeDirectory: home, runningApplications: FakeRunningApplications())
        let sample = homeResult()
        await model.refresh(for: sample, now: now)
        #expect(model.report?.items.contains { $0.name == "Installer.dmg" } == true)

        let updated = sample.removing(paths: ["/Users/test/Downloads/Installer.dmg"])
        #expect(model.refreshKey(for: updated) != model.refreshKey(for: sample))
        await model.refresh(for: updated, now: now)
        #expect(model.report?.items.contains { $0.name == "Installer.dmg" } == false)
        #expect(model.item(atPath: "/Users/test/Downloads/Setup.pkg") != nil)

        let other = result(folder("Other", []), at: "/Volumes/Other")
        #expect(model.report(for: other) == nil)
    }

    @Test("Real cleanup through the engine: rule items move to the Trash and the plan records the module")
    func engineIntegration() async throws {
        let tmp = try TemporaryDirectory()
        let homeURL = try tmp.makeDirectory("home")
        try tmp.makeFile("home/Library/Caches/com.example.App/blob.bin", size: 4_000)
        try tmp.makeFile("home/Library/Logs/app.log", size: 1_000)
        try tmp.makeFile("home/Downloads/Thing.dmg", size: 2_000)

        let scanned = try await FileSystemScanner().scan(root: homeURL, options: ScanOptions(), progress: { _ in })
        let model = RuleCleanupViewModel(module: .junk, homeDirectory: homeURL, runningApplications: FakeRunningApplications())
        await model.refresh(for: scanned, now: now)
        let report = try #require(model.report(for: scanned))
        #expect(report.itemCount == 3)

        let history = InMemoryHistory()
        let engine = SafeCleanupEngine(
            trash: FakeTrash(trashDirectory: tmp.path("FakeTrash")),
            policy: PathSafetyPolicy(homeDirectory: homeURL, protectedPrefixes: []),
            history: history,
            access: FixedLocationAccess(root: scanned.rootURL)
        )
        let operations = FileOperationsModel(
            source: .junkCleaner, actions: RecordingFileActions(), engine: engine,
            metadataReader: FileMetadataService(), sizer: FolderSizeCalculator(), errors: ErrorCenter()
        )
        operations.adviser = { model.advice(for: $0) }
        operations.selection.select(report.items.filter { $0.safety == .safe }.map(\.selectedItem))
        operations.reviewSelectionForTrash()
        guard case .reviewing(let plan) = operations.cleanupStage else {
            Issue.record("Expected review stage")
            return
        }
        #expect(plan.items.count == 2)
        #expect(plan.advice.explainedPaths.count == 2)

        operations.confirmCleanup()
        await operations.waitForCleanup()
        let records = await history.records
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.status == .trashed && $0.source == .junkCleaner })
        #expect(FileManager.default.fileExists(atPath: tmp.path("home/Downloads/Thing.dmg").path), "Unchecked items stay")
        #expect(!FileManager.default.fileExists(atPath: tmp.path("home/Library/Caches/com.example.App").path))
    }
}

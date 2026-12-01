import Foundation
import Testing
@testable import MacCare

// MARK: - Fixtures

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)
private let mb: Int64 = 1_000_000

private func file(_ name: String, _ size: Int64 = 1_000) -> FileNode {
    .leaf(name: name, kind: .file, category: .other, flags: [], logicalSize: size, allocatedSize: size, modificationDate: now)
}

private func folder(_ name: String, kind: FileNode.Kind = .directory, _ children: [FileNode]) -> FileNode {
    .container(name: name, kind: kind, category: .other, flags: [], modificationDate: now, children: children.sorted(by: FileNode.largestFirst))
}

private func result(_ root: FileNode, at path: String = "/Users/test") -> ScanResult {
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

/// A home folder with something for every Smart Care section.
private func homeTree() -> FileNode {
    folder("test", [
        folder("Library", [
            folder("Caches", [folder("com.example.Editor", [file("cache.db", 4_000)])]),
            folder("Logs", [file("install.log", 700)]),
            folder("Developer", [
                folder("Xcode", [
                    // A large file inside DerivedData: listed as a developer file, not a large file.
                    folder("DerivedData", [folder("MyApp-abc", [file("Index.db", 300 * mb)])]),
                ]),
            ]),
            folder("Application Support", [
                folder("MobileSync", [folder("Backup", [folder("00008110-ABC", [file("Manifest.db", 5 * mb)])])]),
                folder("Adobe", [folder("Common", [folder("Media Cache Files", [file("clip.cfa", 2 * mb)])])]),
            ]),
            folder("Containers", [
                folder("com.apple.mail", [folder("Data", [folder("Library", [
                    folder("Mail Downloads", [folder("5F1A", [file("Invoice.pdf", 90_000)])]),
                ])])]),
            ]),
        ]),
        folder("Downloads", [
            file("Setup.dmg", 40 * mb),
            file("movie.mp4.crdownload", 12 * mb),
            folder("report.pdf.download", kind: .package, [file("data", 3_000)]),
        ]),
        folder("Movies", [file("Holiday.mov", 150 * mb)]),
        folder("Documents", [file("Notes.txt", 2_000)]),
    ])
}

// MARK: - Report

@Suite("Smart Care report")
struct SmartCareReportTests {
    let report: SmartCareReport

    init() throws {
        report = try SmartCareReport.make(result: result(homeTree()), homeDirectory: home, now: now)
    }

    private func item(_ name: String) -> RuleCleanupReport.Item? {
        report.ruleItems.first { $0.name == name }
    }

    @Test func recommendsOnlySafeItems() {
        let recommended = Set(report.recommendedItems.map(\.name))
        #expect(recommended.contains("com.example.Editor"))
        #expect(recommended.contains("install.log"))
        #expect(recommended.allSatisfy { name in report.ruleItems.first { $0.name == name }?.safety == .safe })
        #expect(!recommended.contains("Setup.dmg"), "Installers are rated Review")
        #expect(!recommended.contains("00008110-ABC"), "Device backups are rated Caution")
        #expect(report.recommendedBytes == report.recommendedItems.reduce(0) { $0 + $1.allocatedSize })
    }

    @Test func includesDeveloperFiles() {
        #expect(report.developer.items.contains { $0.name == "MyApp-abc" })
    }

    @Test func largeFilesLeaveOutItemsAlreadyListedByRules() {
        let names = report.largeFiles.map(\.name)
        #expect(names == ["Holiday.mov"], "Index.db is inside DerivedData, so it's a developer file")
        #expect(report.largeFileCount == 1)
        #expect(report.largeFileBytes == 150 * mb)
    }

    @Test func reviewItemsAreTheRest() {
        #expect(Set(report.reviewItems.map(\.name)) == Set(report.ruleItems.filter { $0.safety != .safe }.map(\.name)))
        #expect(report.reviewItems.contains { $0.name == "Setup.dmg" })
    }

    @Test func emptyWhenNothingMatches() throws {
        // Scanning a folder inside Home leaves out the Library folder, where most rules look.
        let documents = folder("Documents", [file("a.txt")])
        let empty = try SmartCareReport.make(result: result(documents, at: "/Users/test/Documents"), homeDirectory: home, now: now)
        #expect(empty.isEmpty)
        #expect(empty.unscannedLocations.contains("Library/Caches"))

        let wholeHome = try SmartCareReport.make(result: result(folder("test", [documents])), homeDirectory: home, now: now)
        #expect(wholeHome.isEmpty)
        #expect(wholeHome.unscannedLocations.isEmpty, "Home was scanned, so nothing is missing")
    }

    // MARK: New junk rules

    @Test func findsIncompleteDownloadsAlongsideInstallers() throws {
        #expect(item("movie.mp4.crdownload")?.ruleID == "junk.incompleteDownloads")
        #expect(item("report.pdf.download")?.ruleID == "junk.incompleteDownloads")
        #expect(item("Setup.dmg")?.ruleID == "junk.installers")
    }

    @Test func findsMailAttachmentCopies() {
        let attachment = item("5F1A")
        #expect(attachment?.ruleID == "junk.mailDownloads")
        #expect(attachment?.safety == .safe)
        #expect(attachment?.appBundleIDs.contains("com.apple.mail") == true)
    }

    @Test func findsAdobeMediaCache() {
        #expect(item("Media Cache Files")?.ruleID == "junk.adobeMediaCache")
    }

    @Test func deviceBackupsNeedCaution() {
        let backup = item("00008110-ABC")
        #expect(backup?.ruleID == "junk.deviceBackups")
        #expect(backup?.safety == .caution)
    }
}

// MARK: - View model

@Suite("Smart Care view model")
@MainActor
struct SmartCareViewModelTests {
    private func makeModel(running: [String: String] = [:]) -> (SmartCareViewModel, FileSelectionModel) {
        let selection = FileSelectionModel()
        let model = SmartCareViewModel(selection: selection, homeDirectory: home, runningApplications: FakeRunningApplications(running))
        return (model, selection)
    }

    @Test func checksSafeItemsOncePerScan() async throws {
        let (model, selection) = makeModel()
        let scan = result(homeTree())
        await model.refresh(for: scan, now: now)

        let report = try #require(model.report(for: scan))
        #expect(Set(selection.allItems.map(\.path)) == Set(report.recommendedItems.map(\.path)))
        #expect(!selection.isSelected("/Users/test/Downloads/Setup.dmg"))
        #expect(!selection.isSelected("/Users/test/Movies/Holiday.mov"))

        // The user's choices stick when the same scan's report is rebuilt.
        selection.clear()
        await model.refresh(for: scan, now: now)
        #expect(selection.isEmpty)

        // A new scan checks Safe items again.
        await model.refresh(for: result(homeTree()), now: now)
        #expect(selection.count == report.recommendedItems.count)
    }

    @Test func checkRecommendedRestoresTheSafeItems() async throws {
        let (model, selection) = makeModel()
        await model.refresh(for: result(homeTree()), now: now)
        selection.clear()
        model.checkRecommended()
        #expect(selection.count == model.report?.recommendedItems.count)
    }

    @Test func adviceWarnsAboutRunningAppsAndCaution() async throws {
        let (model, _) = makeModel(running: ["com.apple.mail": "Mail"])
        let scan = result(homeTree())
        await model.refresh(for: scan, now: now)
        let report = try #require(model.report(for: scan))

        let picked = report.ruleItems.filter { $0.name == "5F1A" || $0.name == "00008110-ABC" }.map(\.selectedItem)
        let advice = model.advice(for: picked)
        #expect(advice.notes.contains { $0.contains("“Mail” is running") })
        #expect(advice.notes.contains { $0.contains("rated Caution") })
    }
}

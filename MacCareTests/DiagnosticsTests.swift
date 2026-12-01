import Foundation
import Testing
@testable import MacCare

private let gigabyte: Int64 = 1_000_000_000

private func volume(total: Int64, available: Int64, important: Int64? = nil) -> VolumeInfo {
    VolumeInfo(name: "Disk", formatDescription: nil, totalCapacity: total, availableCapacity: available, availableForImportantUsage: important)
}

@Suite("Storage health")
struct StorageHealthTests {
    @Test("Free space is rated by absolute and relative thresholds", arguments: [
        (Int64(3), HealthLevel.critical),
        (Int64(20), HealthLevel.critical),
        (Int64(40), HealthLevel.warning),
        (Int64(80), HealthLevel.notice),
        (Int64(200), HealthLevel.good),
    ])
    func levels(availableGB: Int64, expected: HealthLevel) {
        let health = StorageHealth.evaluate(volume(total: 500 * gigabyte, available: availableGB * gigabyte))
        #expect(health.level == expected)
    }

    @Test("A small disk with little free space in gigabytes is still critical")
    func absoluteThreshold() {
        #expect(StorageHealth.evaluate(volume(total: 40 * gigabyte, available: 4 * gigabyte)).level == .critical)
        #expect(StorageHealth.evaluate(volume(total: 100 * gigabyte, available: 12 * gigabyte)).level == .warning)
    }

    @Test("Purgeable space macOS can free counts as usable, and is mentioned")
    func purgeable() {
        let health = StorageHealth.evaluate(volume(total: 500 * gigabyte, available: 20 * gigabyte, important: 150 * gigabyte))
        #expect(health.level == .good)
        #expect(health.usableBytes == 150 * gigabyte)
        #expect(health.message.contains("purgeable"))
    }
}

@Suite("Diagnostics report")
struct DiagnosticsReportTests {
    /// A home folder with broken and working links, unfinished downloads, a Trash and a Library.
    private func makeHome() throws -> (TemporaryDirectory, URL) {
        let tmp = try TemporaryDirectory()
        let home = try tmp.makeDirectory("home")
        let fm = FileManager.default
        try tmp.makeFile("home/Documents/real.txt", size: 100)
        try fm.createSymbolicLink(atPath: home.appending(path: "Documents/working").path, withDestinationPath: "real.txt")
        try fm.createSymbolicLink(atPath: home.appending(path: "Documents/broken").path, withDestinationPath: "missing.txt")
        try fm.createSymbolicLink(atPath: home.appending(path: "Documents/loop").path, withDestinationPath: "loop")

        let old = Date().addingTimeInterval(-10 * 86_400)
        try tmp.makeFile("home/Downloads/movie.mp4.crdownload", size: 5_000, modified: old)
        try tmp.makeFile("home/Downloads/new.zip.part", size: 1_000)
        try tmp.makeFile("home/Downloads/Installer.dmg.download/Installer.dmg", size: 2_000)
        try tmp.makeFile("home/Downloads/finished.zip", size: 1_000)
        try tmp.makeFile("home/.hidden/thing.part", size: 1_000)
        try tmp.makeFile("home/Library/Caches/browser/cache.part", size: 1_000)
        try tmp.makeDirectory("home/Library/Containers/com.example.App/Data")
        try fm.createSymbolicLink(atPath: home.appending(path: "Library/Containers/com.example.App/Data/Desktop").path, withDestinationPath: "/nonexistent")
        try tmp.makeFile("home/Apps/Tool.app/Contents/broken.part", size: 1_000)
        try fm.createSymbolicLink(atPath: home.appending(path: "Apps/Tool.app/Contents/link").path, withDestinationPath: "nothing")
        try tmp.makeFile("home/.Trash/old.txt", size: 3_000)
        try fm.createSymbolicLink(atPath: home.appending(path: ".Trash/brokenInTrash").path, withDestinationPath: "gone")
        return (tmp, home.resolvingSymlinksInPath())
    }

    @Test("Broken links, unfinished downloads and the Trash are found, and protected places are skipped")
    func findings() async throws {
        let (tmp, home) = try makeHome()
        let result = try await FileSystemScanner().scan(root: home, options: ScanOptions(), progress: { _ in })
        let report = try DiagnosticsReport.make(result: result, homeDirectory: home)

        #expect(Set(report.brokenLinks.map(\.name)) == ["broken", "loop"])
        #expect(report.brokenLinkCount == 2)
        #expect(report.checkedLinkCount == 3)
        #expect(report.brokenLinks.first { $0.name == "broken" }?.detail.contains("missing.txt") == true)

        #expect(Set(report.incompleteDownloads.map(\.name)) == ["movie.mp4.crdownload", "new.zip.part", "Installer.dmg.download"])
        #expect(report.incompleteDownloads.first?.name == "movie.mp4.crdownload", "Largest first")
        #expect(report.incompleteDownloads.first { $0.name == "new.zip.part" }?.isRecent == true)
        #expect(report.incompleteDownloads.first { $0.name == "movie.mp4.crdownload" }?.isRecent == false)
        #expect(report.incompleteDownloads.first { $0.name == "Installer.dmg.download" }?.detail.contains("Safari") == true)

        let trash = try #require(report.trash)
        #expect(trash.itemCount == 2)
        #expect(trash.bytes >= 3_000)
        #expect(trash.isReadable)
        #expect(report.unreadableCount == 0)
        #expect(report.displayPath(home.appending(path: "Documents").path) == "~/Documents")
        withExtendedLifetime(tmp) {}
    }

    @Test("Links MacCare can't check are counted, not reported as broken")
    func uncheckedLinks() async throws {
        let (tmp, home) = try makeHome()
        defer { withExtendedLifetime(tmp) {} }
        let result = try await FileSystemScanner().scan(root: home, options: ScanOptions(), progress: { _ in })
        let checker = LinkChecker { path in path.hasSuffix("/broken") ? .unchecked : LinkChecker.fileSystem.check(path) }
        let report = try DiagnosticsReport.make(result: result, homeDirectory: home, linkChecker: checker)
        #expect(report.brokenLinks.map(\.name) == ["loop"])
        #expect(report.uncheckedLinkCount == 1)
    }

    @Test("Unreadable items come from the scan's issues; items that vanished don't count")
    func unreadable() throws {
        let root = FileNode.container(name: "home", kind: .directory, category: .other, flags: [], modificationDate: nil, children: [])
        let result = ScanResult(
            rootURL: URL(filePath: "/Users/test"),
            root: root,
            startedAt: Date(),
            duration: .seconds(1),
            issues: [
                ScanIssue(path: "/Users/test/Library/Mail", kind: .permissionDenied, message: "denied"),
                ScanIssue(path: "/Users/test/tmp.txt", kind: .vanished, message: "gone"),
            ],
            totalIssueCount: 5,
            statistics: ScanStatistics(),
            options: ScanOptions()
        )
        let report = try DiagnosticsReport.make(result: result, homeDirectory: URL(filePath: "/Users/test"))
        #expect(report.unreadable.map(\.kind) == [.permissionDenied])
        #expect(report.unreadableCount == 4)
        #expect(report.trash == nil, "No Trash figure when the scan didn't include it")
    }

    @Test("The view model builds reports, explains items in the review, and broken links move to the Trash")
    @MainActor
    func viewModelAndCleanup() async throws {
        let (tmp, home) = try makeHome()
        let result = try await FileSystemScanner().scan(root: home, options: ScanOptions(), progress: { _ in })
        let volumes = FixedVolumeInfo(info: volume(total: 500 * gigabyte, available: 40 * gigabyte))
        let model = DiagnosticsViewModel(volumeInfo: volumes, homeDirectory: home)
        model.refreshVolume()
        #expect(model.storageHealth?.level == .warning)

        await model.refresh(for: result)
        let report = try #require(model.report(for: result))
        let broken = try #require(report.brokenLinks.first { $0.name == "broken" })
        let recent = try #require(report.incompleteDownloads.first { $0.isRecent })
        let advice = model.advice(for: [broken.selectedItem, recent.selectedItem])
        #expect(advice.explainedPaths.count == 2)
        #expect(advice.notes.contains { $0.contains("may still be downloading") })
        #expect(advice.notes.contains { $0.contains("Only the link") })

        let history = InMemoryHistory()
        let engine = SafeCleanupEngine(
            trash: FakeTrash(trashDirectory: tmp.path("FakeTrash")),
            policy: PathSafetyPolicy(homeDirectory: home, protectedPrefixes: []),
            history: history,
            access: FixedLocationAccess(root: home)
        )
        let report2 = await engine.execute(CleanupPlan(selection: [broken.selectedItem], source: .diagnostics, advice: advice)) { _ in }
        #expect(report2.trashed.count == 1, "\(report2.notTrashed.map { $0.message ?? "" })")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: broken.path)) == nil)
        #expect(FileManager.default.fileExists(atPath: home.appending(path: "Documents/real.txt").path))
    }
}

/// Reports a fixed volume.
struct FixedVolumeInfo: VolumeInfoProviding {
    let info: VolumeInfo
    func volumeInfo(for url: URL) throws -> VolumeInfo { info }
}

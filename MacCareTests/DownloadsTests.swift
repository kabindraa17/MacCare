import Foundation
import Testing
@testable import MacCare

private let day: TimeInterval = 86_400

private func app(_ name: String, version: String? = "1.0", alternates: [String] = []) -> InstalledApp {
    InstalledApp(
        url: URL(filePath: "/Applications/\(name).app", directoryHint: .isDirectory),
        name: name, bundleIdentifier: "com.example.\(name.filter(\.isLetter))", version: version,
        alternateNames: alternates, isFromAppStore: false, fileIdentifier: nil, lastUsedDate: nil
    )
}

/// Usage dates by file name. Files not listed have no record.
private struct FixedUsage: DownloadUsageReading {
    var byName: [String: DownloadUsage] = [:]
    func usage(of url: URL) -> DownloadUsage { byName[url.lastPathComponent] ?? DownloadUsage() }
}

private struct FixedApps: ApplicationInventorying {
    let apps: [InstalledApp]
    func applications(in folders: [URL]) async -> ApplicationListing { ApplicationListing(apps: apps, unreadableFolders: []) }
    func supportFiles(for app: InstalledApp, library: URL) async throws -> [AppSupportItem] { [] }
    func filesNamedByBundleIdentifier(library: URL, excluding: Set<String>) async throws -> [String: [AppSupportItem]] { [:] }
}

private func write(_ tmp: TemporaryDirectory, _ path: String, bytes: [UInt8], modified: Date? = nil) throws {
    let url = tmp.path(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(bytes).write(to: url)
    if let modified {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

@Suite("Installer names")
struct InstallerMatcherTests {
    @Test("Names reduce to the app's name", arguments: [
        ("Slack-4.41.97-macOS", "slack"),
        ("googlechrome", "googlechrome"),
        ("Google Chrome", "googlechrome"),
        ("zoomusInstallerFull", "zoomus"),
        ("zoom.us", "zoomus"),
        ("Docker-arm64", "docker"),
        ("Firefox 120.0.1", "firefox"),
        ("VLC-3.0.20-universal", "vlc"),
        ("Postman-osx-10.20.0-x86_64", "postman"),
        ("Visual Studio Code", "visualstudiocode"),
    ])
    func keys(name: String, expected: String) {
        #expect(InstallerMatcher.key(name) == expected)
    }

    @Test("The first version number is found, not an architecture", arguments: [
        ("Slack-4.41.97-macOS", "4.41.97"),
        ("Firefox 120.0.1", "120.0.1"),
        ("Tool_x86_64-2.3", "2.3"),
        ("Tool-v1.2.3", "1.2.3"),
    ])
    func versions(name: String, expected: String) {
        #expect(InstallerMatcher.version(in: name) == expected)
    }

    @Test func noVersion() {
        #expect(InstallerMatcher.version(in: "Docker-arm64") == nil)
        #expect(InstallerMatcher.version(in: "googlechrome") == nil)
    }

    @Test("Versions compare part by part")
    func compare() {
        #expect(InstallerMatcher.compare("4.10", "4.9") == .orderedDescending)
        #expect(InstallerMatcher.compare("1.0", "1") == .orderedSame)
        #expect(InstallerMatcher.compare("2.0.1", "2.1") == .orderedAscending)
    }

    @Test("An installer matches the installed app, and a newer one is pointed out")
    func matching() throws {
        let matcher = InstallerMatcher(apps: [app("Slack", version: "4.41.97"), app("zoom.us", version: "6.0"), app("Google Chrome", version: "120.0")])

        let same = try #require(matcher.match("Slack-4.41.97-macOS.dmg"))
        #expect(same.app.name == "Slack")
        #expect(same.caution == nil)
        #expect(same.detail == "Slack 4.41.97 is installed.")

        let newer = try #require(matcher.match("Slack-4.42.0-macOS.dmg"))
        #expect(newer.caution?.contains("newer than the installed 4.41.97") == true)

        #expect(matcher.match("zoomusInstallerFull.pkg")?.app.name == "zoom.us")
        #expect(matcher.match("googlechrome.dmg")?.app.name == "Google Chrome")
        #expect(matcher.match("Notion-3.0.dmg") == nil, "No installed app has that name")
        #expect(matcher.match("Slacker.dmg") == nil, "Only whole names match")
    }
}

@Suite("Archive names")
struct ArchiveNameTests {
    @Test func stems() {
        #expect(ArchiveName.stem(of: "Photos.zip") == "Photos")
        #expect(ArchiveName.stem(of: "source.tar.gz") == "source")
        #expect(ArchiveName.stem(of: "Report.v2.zip") == "Report.v2")
    }

    @Test("The unpacked folder or app next to an archive is found")
    func unpacked() {
        #expect(ArchiveName.unpackedSibling(of: "Field Notes.zip", among: ["Field Notes.zip", "Field Notes"]) == "Field Notes")
        #expect(ArchiveName.unpackedSibling(of: "Photos.zip", among: ["Photos.zip", "Photos 2"]) == "Photos 2")
        #expect(ArchiveName.unpackedSibling(of: "Tool-2.1.zip", among: ["Tool-2.1.zip", "Tool.app"]) == "Tool.app")
        #expect(ArchiveName.unpackedSibling(of: "source.tar.gz", among: ["source.tar.gz", "source"]) == "source")
        #expect(ArchiveName.unpackedSibling(of: "Report.zip", among: ["Report.zip", "Report.pdf"]) == nil, "A file with another extension isn't its contents")
        #expect(ArchiveName.unpackedSibling(of: "Photos.zip", among: ["Photos.zip", "Photos.tar"]) == nil, "Another archive isn't its contents")
    }

    @Test func copies() {
        #expect(ArchiveName.looksLikeCopy("Invoice (1).pdf"))
        #expect(ArchiveName.looksLikeCopy("Invoice 2.pdf"))
        #expect(ArchiveName.looksLikeCopy("Invoice copy.pdf"))
        #expect(!ArchiveName.looksLikeCopy("Invoice.pdf"))
    }
}

@Suite("Downloads report")
struct DownloadsReportTests {
    private let now = Date()

    /// A home folder whose Downloads holds one of each kind of finding, and some that aren't.
    private func makeHome() throws -> (TemporaryDirectory, URL) {
        let tmp = try TemporaryDirectory()
        let home = try tmp.makeDirectory("home")
        let old = now.addingTimeInterval(-400 * day)

        try tmp.makeFile("home/Downloads/Slack-4.41.97-macOS.dmg", size: 9_000)
        try tmp.makeFile("home/Downloads/Slack-4.50.0-macOS.dmg", size: 9_500)
        try tmp.makeFile("home/Downloads/Mystery Installer.pkg", size: 4_000)
        try tmp.makeFile("home/Downloads/Field Notes.zip", size: 3_000)
        try tmp.makeFile("home/Downloads/Field Notes/notes.txt", size: 2_000)
        try tmp.makeFile("home/Downloads/Postman-osx-10.20.0.zip", size: 6_000)
        // Two copies with the same content, and a file the same size with different content.
        try write(tmp, "home/Downloads/Invoice (1).pdf", bytes: Array(repeating: 1, count: 5_000), modified: now.addingTimeInterval(-day))
        try write(tmp, "home/Downloads/Invoice.pdf", bytes: Array(repeating: 1, count: 5_000), modified: now.addingTimeInterval(-2 * day))
        try write(tmp, "home/Downloads/Other.pdf", bytes: Array(repeating: 2, count: 5_000))
        try tmp.makeFile("home/Downloads/movie.mp4.crdownload", size: 7_000, modified: now.addingTimeInterval(-10 * day))
        try tmp.makeFile("home/Downloads/new.zip.part", size: 1_000)
        try tmp.makeFile("home/Downloads/Old Brochure.pdf", size: 8_000, modified: old)
        // A different size from the brochure: `makeFile` fills every file with the same byte.
        try tmp.makeFile("home/Downloads/Opened Recently.pdf", size: 8_100, modified: old)
        try tmp.makeFile("home/Downloads/Fresh.pdf", size: 1_000)
        try tmp.makeFile("home/Downloads/.DS_Store", size: 6_000, modified: old)
        try tmp.makeFile("home/Documents/Slack-1.0.dmg", size: 1_000)
        return (tmp, home.resolvingSymlinksInPath())
    }

    private var usage: FixedUsage {
        FixedUsage(byName: [
            "Opened Recently.pdf": DownloadUsage(dateAdded: now.addingTimeInterval(-500 * day), lastOpened: now.addingTimeInterval(-3 * day)),
        ])
    }

    private func report(for root: URL, home: URL, oldAfter: DownloadAge = .sixMonths) async throws -> DownloadsReport {
        let result = try await FileSystemScanner().scan(root: root, options: ScanOptions(), progress: { _ in })
        return try DownloadsReport.make(
            result: result, homeDirectory: home, apps: [app("Slack", version: "4.41.97"), app("Postman", version: "10.20.0")],
            usage: usage, oldAfter: oldAfter, now: now
        )
    }

    @Test("Each kind of download that can probably go is found, once")
    func findings() async throws {
        let (tmp, home) = try makeHome()
        let report = try await report(for: home, home: home)
        _ = tmp

        #expect(report.coverage == .scanned)
        #expect(report.itemCount == 14, "Hidden files aren't counted")
        func names(_ finding: DownloadFinding) -> [String] { report.items(finding).map(\.name) }

        #expect(names(.installer) == ["Slack-4.41.97-macOS.dmg", "Postman-osx-10.20.0.zip", "Slack-4.50.0-macOS.dmg", "Mystery Installer.pkg"],
                "Matched installers first, largest first; then newer ones; then unmatched")
        let newer = try #require(report.items(.installer).first { $0.name == "Slack-4.50.0-macOS.dmg" })
        #expect(newer.appName == "Slack")
        #expect(newer.caution?.contains("update") == true)
        let mystery = try #require(report.items(.installer).first { $0.name == "Mystery Installer.pkg" })
        #expect(mystery.isUnmatchedInstaller)

        #expect(names(.unpackedArchive) == ["Field Notes.zip"])
        #expect(report.items(.unpackedArchive).first?.detail == "Its contents are in “Field Notes” next to it.")

        #expect(names(.duplicate) == ["Invoice (1).pdf"], "The copy is listed, not the original, and not the same-size file with other content")
        #expect(report.items(.duplicate).first?.keptCopy?.path.hasSuffix("/Downloads/Invoice.pdf") == true)

        #expect(Set(names(.unfinished)) == ["movie.mp4.crdownload", "new.zip.part"])
        #expect(report.items(.unfinished).first { $0.name == "new.zip.part" }?.caution != nil, "A recent one may still be downloading")
        #expect(report.items(.unfinished).first { $0.name == "movie.mp4.crdownload" }?.caution == nil)

        #expect(names(.old) == ["Old Brochure.pdf"], "Opened recently and new files aren't old")

        #expect(Set(report.items.map(\.path)).count == report.items.count, "No item is listed twice")
        #expect(!report.items.contains { $0.path.contains("/Documents/") }, "Only Downloads is looked at")
    }

    @Test("A longer age lists fewer old downloads")
    func age() async throws {
        let (tmp, home) = try makeHome()
        _ = tmp
        #expect(try await report(for: home, home: home, oldAfter: .twoYears).items(.old).isEmpty)
    }

    @Test("A scan of Downloads itself works, and a scan without it says so")
    func coverage() async throws {
        let (tmp, home) = try makeHome()
        _ = tmp
        let direct = try await report(for: home.appending(path: "Downloads"), home: home)
        #expect(direct.coverage == .scanned)
        #expect(direct.items(.unpackedArchive).map(\.name) == ["Field Notes.zip"])

        let elsewhere = try await report(for: home.appending(path: "Documents"), home: home)
        #expect(elsewhere.coverage == .notInScan)
        #expect(elsewhere.items.isEmpty)
    }

    @Test("The review explains unmatched and newer installers, and keeps a copy of each duplicate")
    @MainActor
    func advice() async throws {
        let (tmp, home) = try makeHome()
        _ = tmp
        let result = try await FileSystemScanner().scan(root: home, options: ScanOptions(), progress: { _ in })
        let model = DownloadsViewModel(inventory: FixedApps(apps: [app("Slack", version: "4.41.97")]), usage: usage, homeDirectory: home)
        await model.refresh(for: result, now: now)
        let report = try #require(model.report(for: result))

        let advice = model.advice(for: report.items.map(\.selectedItem))
        #expect(advice.notes.contains { $0.contains("1 installer doesn't match an installed app") })
        #expect(advice.notes.contains { $0.contains("newer than the installed app") })
        #expect(advice.notes.contains { $0.contains("same content as another download") })
        let copy = try #require(report.items(.duplicate).first)
        let kept = try #require(copy.keptCopy)
        #expect(advice.requiredCopies[copy.path]?.map(\.path) == [kept.path])
        #expect(advice.explainedPaths == Set(report.items.map(\.path)))
    }
}

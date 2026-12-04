#if DEBUG
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Launch configuration for the end-to-end UI tests in `MacCareUITests`.
///
/// When the UI tests launch MacCare with `MACCARE_UI_TESTING=1` in the environment, the app runs
/// against a throwaway fixture instead of the user's files:
/// - A fixture Home folder is built inside the app container with known large files, duplicates,
///   caches, logs and a Node project, so every feature has something predictable to find.
/// - The folder picker returns that folder at once instead of showing `NSOpenPanel`, which UI tests
///   can't drive reliably and which would grant access to real folders.
/// - "Move to Trash" moves items into a fixture `.Trash` folder, never the real Trash.
/// - Settings, history and scan summaries are stored in a fresh folder for every launch.
///
/// This code is compiled into Debug builds only.
enum UITestEnvironment {
    /// Turns on UI testing mode.
    static let activeKey = "MACCARE_UI_TESTING"
    /// When set, the fixture Home folder is already a scan location at launch, so a test can skip
    /// the Add Folder step.
    static let preseedLocationKey = "MACCARE_UI_TESTING_PRESEED_LOCATION"

    static var isActive: Bool {
        ProcessInfo.processInfo.environment[activeKey] == "1"
    }

    /// When set, the welcome guide opens at launch as it does the first time. Otherwise UI tests
    /// start with it already seen.
    static let welcomeKey = "MACCARE_UI_TESTING_WELCOME"

    static var showsWelcome: Bool {
        ProcessInfo.processInfo.environment[welcomeKey] == "1"
    }

    static var preseedsLocation: Bool {
        ProcessInfo.processInfo.environment[preseedLocationKey] == "1"
    }

    /// Gives the main window the same size and position on every run, fully on the primary
    /// display. Otherwise the window frame saved by an earlier run can leave parts of the window
    /// off screen, where UI tests can't click them.
    @MainActor
    static func arrangeWindow() {
        guard isActive else { return }
        DispatchQueue.main.async {
            guard let screen = NSScreen.screens.first,
                  let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
            let visible = screen.visibleFrame
            let size = NSSize(width: min(1200, visible.width), height: min(780, visible.height))
            window.setFrame(
                NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height),
                display: true
            )
        }
    }
}

/// The files and folders the UI tests expect. Names here are the strings the tests look for, so
/// keep them in sync with `MacCareUITests/Support/Fixture.swift`.
struct UITestFixture {
    /// Folder for this launch: holds the fixture Home, its Trash and the app's stored data.
    let runDirectory: URL
    /// The folder the picker returns and the app treats as the user's Home.
    let home: URL
    /// Where "Move to Trash" puts items.
    let trash: URL
    /// Where repositories store settings, history and scan summaries.
    let storage: URL

    static let homeName = "UITestHome"
    /// The fixture's stand-in for iCloud Drive, inside its Home folder.
    static let cloudFolder = "Library/Mobile Documents/com~apple~CloudDocs"
    /// A file the fixture reports as safely in iCloud.
    static let cloudFileName = "Keynote Export.mov"
    /// A file the fixture reports as not uploaded, because iCloud storage is full.
    static let notUploadedFileName = "Field Recording.wav"

    /// Builds a fresh fixture. Earlier runs are removed first, since only one app instance runs
    /// UI tests at a time.
    static func make() throws -> UITestFixture {
        let fileManager = FileManager.default
        let base = URL.applicationSupportDirectory.appending(path: "MacCareUITests", directoryHint: .isDirectory)
        try? fileManager.removeItem(at: base)

        let run = base.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let fixture = UITestFixture(
            runDirectory: run,
            home: run.appending(path: homeName, directoryHint: .isDirectory),
            trash: run.appending(path: ".Trash", directoryHint: .isDirectory),
            storage: run.appending(path: "Storage", directoryHint: .isDirectory)
        )
        try fixture.populate()
        return fixture
    }

    private func populate() throws {
        let fileManager = FileManager.default
        for directory in [home, trash, storage] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        // Large & Old Files: one file over the default 100 MB threshold, and one that's old.
        try writeFile("Movies/Holiday Video.mov", megabytes: 120, seed: 1)
        try writeFile("Documents/Old Report.pdf", megabytes: 2, seed: 2, ageInDays: 800)

        // Duplicate Finder: two identical 2 MB files in different folders (over the 1 MB default).
        try writeFile("Documents/Contract.pdf", megabytes: 2, seed: 3)
        try writeFile("Downloads/Contract copy.pdf", megabytes: 2, seed: 3)

        // Storage Analyzer and File Browser: a small, unique file safe to move to the Trash.
        try writeFile("Desktop/Scratch Notes.txt", bytes: 4_096, seed: 4)

        // Smart Junk Cleaner: an app cache and an app log inside the fixture Library.
        try writeFile("Library/Caches/com.example.FixtureApp/Cache.db", bytes: 512_000, seed: 5)
        try writeFile("Library/Logs/FixtureApp/FixtureApp.log", bytes: 64_000, seed: 6)

        // Developer Cleanup: a Node project with node_modules.
        try writeFile("Projects/WebApp/package.json", bytes: 200, seed: 7)
        try writeFile("Projects/WebApp/node_modules/left-pad/index.js", bytes: 256_000, seed: 8)

        // Similar Photos: the same scene at two sizes and brightness levels, and a different one.
        try writeImage("Pictures/Beach.png", width: 1200, height: 900, scene: .disk, brightness: 0)
        try writeImage("Pictures/Beach small.png", width: 600, height: 450, scene: .disk, brightness: 12)
        try writeImage("Pictures/Mountain.png", width: 1200, height: 900, scene: .stripes, brightness: 0)

        // Startup items: a launch agent left behind by an app that's gone.
        let agent = home.appending(path: "Library/LaunchAgents/com.example.FixtureSync.plist")
        try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist: NSDictionary = [
            "Label": "com.example.FixtureSync",
            "Program": "/Applications/FixtureSync.app/Contents/MacOS/FixtureSync",
            "RunAtLoad": true,
        ]
        try plist.write(to: agent)

        // Security Check: an unsigned helper in a hidden folder that no app claims, a script with
        // an Apple-style name, and an agent that runs one of Apple's own programs.
        let support = home.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        let helper = support.appending(path: ".fixture-helper/helper")
        try writeScript(helper)
        try writeAgent("com.example.HiddenHelper", ["Program": helper.path])
        let updater = support.appending(path: "FixtureUpdater/update.sh")
        try writeScript(updater)
        try writeAgent("com.apple.fixture.updater", ["ProgramArguments": ["/bin/sh", updater.path]])
        try writeAgent("com.example.FixtureClock", ["Program": "/usr/bin/true"])

        // iCloud Downloads: two files over the 10 MB default in the stand-in for iCloud Drive.
        // `UITestCloudFiles` reports where each stands in iCloud.
        try writeFile("\(Self.cloudFolder)/\(Self.cloudFileName)", megabytes: 12, seed: 9)
        try writeFile("\(Self.cloudFolder)/\(Self.notUploadedFileName)", megabytes: 11, seed: 10)

        // Downloads: an installer for an app in the fixture's Applications folder, an archive
        // that's already unpacked, a file downloaded twice, an unfinished download and an old one.
        // All are under 1 MB, so other features' defaults don't list them.
        try writeApp("Applications/Fixture Editor.app", version: "2.1", bundleIdentifier: "com.example.FixtureEditor")
        try writeFile("Downloads/FixtureEditor-2.1-universal.dmg", bytes: 300_000, seed: 11)
        try writeFile("Downloads/Field Notes.zip", bytes: 120_000, seed: 12)
        try writeFile("Downloads/Field Notes/Notes.txt", bytes: 100_000, seed: 13)
        try writeFile("Downloads/Invoice.pdf", bytes: 200_000, seed: 14)
        try writeFile("Downloads/Invoice (1).pdf", bytes: 200_000, seed: 14)
        try writeFile("Downloads/Song.mp3.crdownload", bytes: 150_000, seed: 15, ageInDays: 3)
        try writeFile("Downloads/Old Brochure.pdf", bytes: 250_000, seed: 16, ageInDays: 400)
    }

    /// An app bundle with just enough in it to be listed as installed.
    private func writeApp(_ relativePath: String, version: String, bundleIdentifier: String) throws {
        let contents = home.appending(path: relativePath).appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: NSDictionary = [
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleShortVersionString": version,
            "CFBundlePackageType": "APPL",
        ]
        try info.write(to: contents.appending(path: "Info.plist"))
    }

    private func writeScript(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func writeAgent(_ label: String, _ keys: [String: Any]) throws {
        var plist = keys
        plist["Label"] = label
        plist["RunAtLoad"] = true
        try (plist as NSDictionary).write(to: home.appending(path: "Library/LaunchAgents/\(label).plist"))
    }

    private enum Scene {
        /// A left-to-right gradient with a bright disk.
        case disk
        /// Soft vertical stripes.
        case stripes

        func value(u: Double, v: Double) -> Double {
            switch self {
            case .disk:
                let inDisk = (u - 0.3) * (u - 0.3) + (v - 0.4) * (v - 0.4) < 0.03
                return inDisk ? 235 : 40 + 150 * u
            case .stripes:
                return 128 + 90 * sin(u * 3 * .pi)
            }
        }
    }

    /// Writes a PNG of `scene` with light noise, so it doesn't compress to almost nothing.
    private func writeImage(_ relativePath: String, width: Int, height: Int, scene: Scene, brightness: Double) throws {
        let url = home.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var random: UInt32 = 2_463_534_242
        for y in 0..<height {
            for x in 0..<width {
                random ^= random << 13; random ^= random >> 17; random ^= random << 5
                let noise = Double(random % 13) - 6
                let base = scene.value(u: Double(x) / Double(width), v: Double(y) / Double(height)) + brightness + noise
                let level = UInt8(max(0, min(255, base)))
                let offset = (y * width + x) * 4
                pixels[offset] = level
                pixels[offset + 1] = level
                pixels[offset + 2] = UInt8(max(0, min(255, base * 0.8)))
            }
        }

        let image = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )?.makeImage()
        }
        guard let image,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    private func writeFile(_ relativePath: String, megabytes: Int, seed: UInt8, ageInDays: Int? = nil) throws {
        try writeFile(relativePath, bytes: megabytes * 1_000_000, seed: seed, ageInDays: ageInDays)
    }

    /// Writes real (non-sparse) data so allocated size matches the logical size. Files with the
    /// same seed and size have identical contents.
    private func writeFile(_ relativePath: String, bytes: Int, seed: UInt8, ageInDays: Int? = nil) throws {
        let url = home.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let chunkSize = 1_000_000
        var chunk = Data(count: min(chunkSize, bytes))
        chunk.withUnsafeMutableBytes { buffer in
            for index in buffer.indices {
                buffer[index] = UInt8(truncatingIfNeeded: index &* 31 &+ Int(seed))
            }
        }

        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var remaining = bytes
        while remaining > 0 {
            let count = min(remaining, chunk.count)
            try handle.write(contentsOf: count == chunk.count ? chunk : chunk.prefix(count))
            remaining -= count
        }

        if let ageInDays {
            let date = Date().addingTimeInterval(-Double(ageInDays) * 86_400)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }
}

/// Returns the fixture Home folder instead of showing the system folder picker.
@MainActor
struct UITestFolderPicker: FolderPicking {
    let folder: URL

    func pickFolders(prompt: String, message: String, startingAt directory: URL?) async -> [URL] {
        [folder]
    }
}

/// Moves items into the fixture's `.Trash` folder instead of the real Trash.
struct UITestTrash: TrashOperation {
    let trash: URL

    func moveToTrash(_ url: URL) throws -> URL? {
        let fileManager = FileManager.default
        var destination = trash.appending(path: url.lastPathComponent)
        var attempt = 1
        while fileManager.fileExists(atPath: destination.path) {
            attempt += 1
            let name = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            destination = trash.appending(path: ext.isEmpty ? "\(name) \(attempt)" : "\(name) \(attempt).\(ext)")
        }
        try fileManager.moveItem(at: url, to: destination)
        return destination
    }
}

/// Keeps scan locations in memory. The fixture lives inside the app container, so no
/// security-scoped bookmark is needed to read it.
actor UITestScanLocationRepository: ScanLocationRepository {
    private var locations: [ScanLocation] = []

    init(preseeded: [URL] = []) {
        locations = preseeded.map(Self.location(for:))
    }

    func loadLocations() -> [ScanLocation] {
        locations
    }

    func addLocation(for url: URL) -> ScanLocation {
        let path = url.standardizedFileURL.path
        if let existing = locations.first(where: { $0.path == path }) {
            return existing
        }
        let location = Self.location(for: url)
        locations.append(location)
        return location
    }

    func removeLocation(id: UUID) {
        locations.removeAll { $0.id == id }
    }

    func beginAccess(to location: ScanLocation) -> SecurityScopedAccess {
        SecurityScopedAccess(url: URL(filePath: location.path, directoryHint: .isDirectory))
    }

    private static func location(for url: URL) -> ScanLocation {
        let path = url.standardizedFileURL.path
        return ScanLocation(
            id: UUID(),
            displayName: url.lastPathComponent,
            path: path,
            bookmarkData: Data(),
            addedAt: Date()
        )
    }
}

/// Treats each fixture download's modification date as the date it was added, since every fixture
/// file is added just before the tests run. Nothing was ever opened.
struct UITestDownloadUsage: DownloadUsageReading {
    func usage(of url: URL) -> DownloadUsage {
        DownloadUsage(dateAdded: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, lastOpened: nil)
    }
}

/// Reports the fixture's iCloud Drive files as in iCloud, or as not uploaded because storage is
/// full, and removes downloads by remembering them, since the fixture isn't really in iCloud.
final class UITestCloudFiles: CloudStatusReading, CloudDownloadRemoving, @unchecked Sendable {
    let cloudFolder: String
    private let lock = NSLock()
    private var removed: Set<String> = []

    init(home: URL) {
        cloudFolder = home.appending(path: UITestFixture.cloudFolder).path
    }

    func snapshot(of url: URL) -> CloudFileSnapshot? {
        guard url.path.hasPrefix(cloudFolder + "/"), !lock.withLock({ removed.contains(url.path) }),
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        let state: CloudFileState = url.lastPathComponent == UITestFixture.notUploadedFileName
            ? .notUploaded(reason: "Your iCloud storage is full")
            : .inCloud
        return CloudFileSnapshot(state: state, modificationDate: values.contentModificationDate, fileSize: values.fileSize.map(Int64.init))
    }

    func removeDownload(of url: URL) throws {
        _ = lock.withLock { removed.insert(url.path) }
    }
}

extension DependencyContainer {
    /// Wiring for UI tests: real scanning, cleanup and restore code, pointed at the fixture.
    static func uiTesting(fixture: UITestFixture) -> DependencyContainer {
        let locations = UITestScanLocationRepository(preseeded: UITestEnvironment.preseedsLocation ? [fixture.home] : [])
        let history = FileCleanupHistoryRepository(storeURL: fixture.storage.appending(path: "cleanup-history.json"))
        let access = LocationAccessRegistry(repository: locations)
        var initialPreferences = UserPreferences()
        initialPreferences.hasSeenWelcome = !UITestEnvironment.showsWelcome
        let preferences = InMemoryPreferencesRepository(initialPreferences)
        let cloudFiles = UITestCloudFiles(home: fixture.home)
        return DependencyContainer(
            scanner: FileSystemScanner(),
            volumeInfo: VolumeInfoService(),
            locationRepository: locations,
            summaryRepository: FileScanSummaryRepository(storeURL: fixture.storage.appending(path: "scan-summaries.json")),
            historyRepository: history,
            locationAccess: access,
            directoryLister: FileSystemBrowser(),
            folderSizer: FolderSizeCalculator(),
            metadataReader: FileMetadataService(),
            cleanupEngine: SafeCleanupEngine(
                trash: UITestTrash(trash: fixture.trash), policy: PathSafetyPolicy(), history: history, access: access, protectedFolders: preferences
            ),
            fileActions: WorkspaceFileActions(),
            folderPicker: UITestFolderPicker(folder: fixture.home),
            preferencesRepository: preferences,
            folderSnapshots: FileFolderSnapshotRepository(storeURL: fixture.storage.appending(path: "folder-snapshots.json")),
            trashFolder: fixture.trash,
            cloudStatusReader: cloudFiles,
            cloudDownloadRemover: cloudFiles,
            downloadUsage: UITestDownloadUsage(),
            homeDirectory: fixture.home
        )
    }
}
#endif

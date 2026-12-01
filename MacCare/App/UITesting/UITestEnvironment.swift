#if DEBUG
import AppKit
import Foundation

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

extension DependencyContainer {
    /// Wiring for UI tests: real scanning, cleanup and restore code, pointed at the fixture.
    static func uiTesting(fixture: UITestFixture) -> DependencyContainer {
        let locations = UITestScanLocationRepository(preseeded: UITestEnvironment.preseedsLocation ? [fixture.home] : [])
        let history = FileCleanupHistoryRepository(storeURL: fixture.storage.appending(path: "cleanup-history.json"))
        let access = LocationAccessRegistry(repository: locations)
        let preferences = InMemoryPreferencesRepository()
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
            homeDirectory: fixture.home
        )
    }
}
#endif

import CoreServices
import Foundation

/// The apps found in some folders.
struct ApplicationListing: Sendable {
    let apps: [InstalledApp]
    /// Folders that exist but couldn't be read.
    let unreadableFolders: [String]
}

/// Finds installed apps and the files they keep in the Library folder. Reads metadata only, never
/// file contents, and must run off the main actor.
protocol ApplicationInventorying: Sendable {
    /// Apps in these folders and in the ordinary folders directly inside them.
    func applications(in folders: [URL]) async -> ApplicationListing
    /// Files the app keeps in `library`, measured.
    func supportFiles(for app: InstalledApp, library: URL) async throws -> [AppSupportItem]
    /// Files in `library` named after a bundle identifier, measured, keyed by that identifier.
    /// Apple's own files and paths in `excluding` are left out.
    func filesNamedByBundleIdentifier(library: URL, excluding: Set<String>) async throws -> [String: [AppSupportItem]]
}

/// Reads app bundles and the Library folder with `FileManager`.
actor ApplicationInventory: ApplicationInventorying {
    private let sizer: any FolderSizing

    init(sizer: any FolderSizing = FolderSizeCalculator()) {
        self.sizer = sizer
    }

    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey,
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey, .fileIdentifierKey,
    ]
    private static let keySet = Set(keys)

    // MARK: - Apps

    func applications(in folders: [URL]) -> ApplicationListing {
        var apps: [InstalledApp] = []
        var unreadable: [String] = []
        var seen = Set<String>()

        for folder in folders {
            let entries: [URL]
            do {
                entries = try contents(of: folder)
            } catch {
                if ScanIssue.Kind.classify(error) != .vanished { unreadable.append(folder.path) }
                continue
            }
            for entry in entries {
                if Task.isCancelled { break }
                if entry.pathExtension == "app" {
                    if seen.insert(entry.path).inserted, let app = Self.readApp(at: entry) { apps.append(app) }
                    continue
                }
                // Folders such as Utilities, or a developer's folder of apps. Packages aren't opened.
                guard let values = try? entry.resourceValues(forKeys: Self.keySet),
                      values.isDirectory == true, values.isPackage != true, values.isSymbolicLink != true, values.isHidden != true,
                      let nested = try? contents(of: entry) else { continue }
                for app in nested where app.pathExtension == "app" && seen.insert(app.path).inserted {
                    if let installed = Self.readApp(at: app) { apps.append(installed) }
                }
            }
        }
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return ApplicationListing(apps: apps, unreadableFolders: unreadable)
    }

    private func contents(of folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Self.keys, options: [.skipsHiddenFiles])
    }

    static func readApp(at url: URL) -> InstalledApp? {
        guard let values = try? url.resourceValues(forKeys: keySet), values.isDirectory == true, values.isSymbolicLink != true else {
            return nil
        }
        let info = NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist")) as? [String: Any] ?? [:]
        let fileName = url.deletingPathExtension().lastPathComponent
        let alternates = ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"]
            .compactMap { info[$0] as? String }
            .filter { $0 != fileName }
        let receipt = url.appending(path: "Contents/_MASReceipt/receipt").path

        return InstalledApp(
            url: url,
            name: fileName,
            bundleIdentifier: info["CFBundleIdentifier"] as? String,
            version: info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String,
            alternateNames: alternates,
            isFromAppStore: FileManager.default.fileExists(atPath: receipt),
            fileIdentifier: values.fileIdentifier,
            lastUsedDate: spotlightDate(kMDItemLastUsedDate, of: url),
            addedDate: spotlightDate(kMDItemDateAdded, of: url)
        )
    }

    /// A date Spotlight recorded for the app, such as when it was last opened or added.
    private static func spotlightDate(_ attribute: CFString, of url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, attribute) as? Date
    }

    // MARK: - Support files

    /// Where an app's files may be, relative to the Library folder.
    struct Candidate: Hashable, Sendable {
        let relativePath: String
        let kind: AppFileKind
        let matchedByName: Bool
    }

    /// Exact locations for an app's files. Locations that need a folder listing, such as per-host
    /// settings, are found separately.
    static func candidates(for app: InstalledApp) -> [Candidate] {
        var result: [Candidate] = []
        if let id = app.bundleIdentifier, BundleIdentifier.looksLikeBundleIdentifier(id) {
            func add(_ kind: AppFileKind, _ name: String) {
                result.append(Candidate(relativePath: kind.folder + "/" + name, kind: kind, matchedByName: false))
            }
            add(.applicationSupport, id)
            add(.caches, id)
            add(.preferences, id + ".plist")
            add(.savedState, id + ".savedState")
            add(.logs, id)
            add(.httpStorage, id)
            add(.httpStorage, id + ".binarycookies")
            add(.webKit, id)
            add(.cookies, id + ".binarycookies")
            add(.containers, id)
            add(.applicationScripts, id)
            add(.launchAgents, id + ".plist")
        }
        for name in app.folderNames {
            for kind in [AppFileKind.applicationSupport, .caches, .logs] {
                result.append(Candidate(relativePath: kind.folder + "/" + name, kind: kind, matchedByName: true))
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.relativePath.lowercased()).inserted }
    }

    func supportFiles(for app: InstalledApp, library: URL) async throws -> [AppSupportItem] {
        var found: [(URL, AppFileKind, Bool)] = Self.candidates(for: app).map {
            (library.appending(path: $0.relativePath), $0.kind, $0.matchedByName)
        }

        if let id = app.bundleIdentifier, BundleIdentifier.looksLikeBundleIdentifier(id) {
            let lowered = id.lowercased()
            // Per-host settings (“id.<UUID>.plist”) and helper launch agents (“id.helper.plist”).
            for (folder, kind) in [("Preferences/ByHost", AppFileKind.preferences), ("LaunchAgents", .launchAgents)] {
                for entry in (try? FileManager.default.contentsOfDirectory(atPath: library.appending(path: folder).path)) ?? []
                where entry.lowercased().hasPrefix(lowered + ".") && entry.hasSuffix(".plist") {
                    found.append((library.appending(path: folder).appending(path: entry), kind, false))
                }
            }
            // Shared containers are named “group.id” or “TEAMID.id”.
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: library.appending(path: "Group Containers").path)) ?? []
            where entry.lowercased() == "group." + lowered || entry.lowercased().hasSuffix("." + lowered) {
                found.append((library.appending(path: "Group Containers").appending(path: entry), .groupContainers, false))
            }
        }

        var items: [AppSupportItem] = []
        var seen = Set<String>()
        for (url, kind, byName) in found {
            try Task.checkCancellation()
            guard let item = try await makeItem(at: url, kind: kind, matchedByName: byName) else { continue }
            // A case-insensitive volume finds the same item under different spellings.
            guard seen.insert(item.path.lowercased()).inserted else { continue }
            items.append(item)
        }
        return Self.sorted(items)
    }

    // MARK: - Leftovers

    /// Library folders where apps name their files after their bundle identifier, and the suffix
    /// each file has after the identifier.
    static let leftoverFolders: [(kind: AppFileKind, suffix: String)] = [
        (.applicationSupport, ""), (.caches, ""), (.preferences, ".plist"), (.savedState, ".savedState"),
        (.logs, ""), (.httpStorage, ""), (.httpStorage, ".binarycookies"), (.webKit, ""), (.cookies, ".binarycookies"),
        (.containers, ""), (.applicationScripts, ""),
    ]

    func filesNamedByBundleIdentifier(library: URL, excluding: Set<String>) async throws -> [String: [AppSupportItem]] {
        var groups: [String: [AppSupportItem]] = [:]
        var listings: [String: [String]] = [:]

        for (kind, suffix) in Self.leftoverFolders {
            let folder = library.appending(path: kind.folder)
            if listings[kind.folder] == nil {
                listings[kind.folder] = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            }
            for entry in listings[kind.folder] ?? [] {
                try Task.checkCancellation()
                let identifier: String
                if suffix.isEmpty {
                    guard !entry.contains(".binarycookies"), !entry.hasSuffix(".plist") else { continue }
                    identifier = entry
                } else {
                    guard entry.hasSuffix(suffix) else { continue }
                    identifier = String(entry.dropLast(suffix.count))
                }
                guard BundleIdentifier.looksLikeBundleIdentifier(identifier),
                      !identifier.lowercased().hasPrefix("com.apple."),
                      !CleanupRuleSet.protectedCacheNames.contains(entry) else { continue }
                let url = folder.appending(path: entry)
                guard !excluding.contains(url.path),
                      let item = try await makeItem(at: url, kind: kind, matchedByName: false) else { continue }
                groups[identifier, default: []].append(item)
            }
        }
        return groups.mapValues(Self.sorted)
    }

    // MARK: - Helpers

    private func makeItem(at url: URL, kind: AppFileKind, matchedByName: Bool) async throws -> AppSupportItem? {
        guard let values = try? url.resourceValues(forKeys: Self.keySet), values.isSymbolicLink != true else { return nil }
        let nodeKind: FileNode.Kind = values.isDirectory == true ? (values.isPackage == true ? .package : .directory) : .file

        var size: Int64?
        if nodeKind == .file {
            size = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        } else if !kind.isProtectedByMacOS {
            do {
                size = try await sizer.size(of: url).allocatedSize
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                size = nil
            }
        }
        return AppSupportItem(
            url: URL(filePath: url.path, directoryHint: nodeKind.isContainer ? .isDirectory : .notDirectory),
            fileKind: kind,
            nodeKind: nodeKind,
            allocatedSize: size,
            modificationDate: values.contentModificationDate,
            matchedByName: matchedByName
        )
    }

    private static func sorted(_ items: [AppSupportItem]) -> [AppSupportItem] {
        items.sorted { ($0.allocatedSize ?? 0, $1.path) > ($1.allocatedSize ?? 0, $0.path) }
    }
}

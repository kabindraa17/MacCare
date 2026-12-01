import Foundation
import Observation

/// The folders the user granted access to.
@Observable
@MainActor
final class ScanLocationsModel {
    private(set) var locations: [ScanLocation] = []
    private(set) var isLoaded = false
    /// Locations MacCare couldn't open the last time it tried, with the reason.
    private(set) var unavailable: [UUID: String] = [:]

    private let repository: any ScanLocationRepository
    private let access: any LocationAccessProviding
    private let picker: any FolderPicking
    private let errors: ErrorCenter

    init(repository: any ScanLocationRepository, access: any LocationAccessProviding, picker: any FolderPicking, errors: ErrorCenter) {
        self.repository = repository
        self.access = access
        self.picker = picker
        self.errors = errors
    }

    func load() async {
        do {
            locations = try await repository.loadLocations()
        } catch {
            errors.present("Couldn't Load Scan Locations", error)
        }
        isLoaded = true
    }

    func location(id: UUID?) -> ScanLocation? {
        guard let id else { return nil }
        return locations.first { $0.id == id }
    }

    /// Shows the folder picker and saves access to every chosen folder.
    @discardableResult
    func addFolders(startingAt directory: URL = SystemPaths.realHomeDirectory) async -> [ScanLocation] {
        let urls = await picker.pickFolders(
            prompt: "Allow Access",
            message: "Choose folders MacCare may scan. MacCare can only read folders you choose, and it remembers them securely until you remove them in Settings.",
            startingAt: directory
        )
        guard !urls.isEmpty else { return [] }

        var added: [ScanLocation] = []
        for url in urls {
            do {
                added.append(try await repository.addLocation(for: url))
            } catch {
                errors.present("Couldn't Add “\(url.lastPathComponent)”", error)
            }
        }
        await load()
        return added
    }

    /// Shows the folder picker without saving access, for settings that only need paths.
    func chooseFolders(prompt: String, message: String) async -> [URL] {
        await picker.pickFolders(prompt: prompt, message: message, startingAt: SystemPaths.realHomeDirectory)
    }

    /// Opens access to every saved folder and returns the URLs of those that are open. Features
    /// that work across folders, such as Applications and Restore, use these as their limits.
    /// Folders that can't be opened are noted in `unavailable`.
    func openAllAccess() async -> [URL] {
        var problems: [UUID: String] = [:]
        for location in locations {
            do {
                let url = try await access.rootURL(for: location)
                if let problem = Self.problem(with: url, name: location.displayName) {
                    problems[location.id] = problem
                }
            } catch {
                problems[location.id] = error.localizedDescription
            }
        }
        unavailable = problems
        let blocked = Set(problems.keys)
        let roots = await access.activeRoots()
        // A folder in the Trash still resolves, but it's no place to scan or put things back.
        let blockedPaths = Set(locations.filter { blocked.contains($0.id) }.map(\.path))
        return roots.filter { !blockedPaths.contains($0.standardizedFileURL.path) && !Self.isInTrash($0) }
    }

    /// Why a resolved folder can't be used, or `nil` if it can.
    static func problem(with url: URL, name: String) -> String? {
        if isInTrash(url) {
            return "“\(name)” is in the Trash. Put it back in Finder, or choose another folder."
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "“\(name)” can't be found. If it's on an external disk, connect the disk."
        }
        return nil
    }

    private static func isInTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// Asks the user to choose a folder again for a location MacCare can't open, and replaces it.
    /// Nothing changes if the user cancels.
    @discardableResult
    func locateAgain(_ location: ScanLocation) async -> ScanLocation? {
        let urls = await picker.pickFolders(
            prompt: "Choose",
            message: "MacCare can't open “\(location.displayName)”. Choose the folder again, or choose where it is now.",
            startingAt: URL(filePath: location.path).deletingLastPathComponent()
        )
        guard let url = urls.first else { return nil }
        await access.revokeAccess(to: location.id)
        do {
            try await repository.removeLocation(id: location.id)
            let added = try await repository.addLocation(for: url)
            await load()
            _ = await openAllAccess()
            return added
        } catch {
            errors.present("Couldn't Update “\(location.displayName)”", error)
            await load()
            return nil
        }
    }

    func remove(_ location: ScanLocation) async {
        unavailable.removeValue(forKey: location.id)
        await access.revokeAccess(to: location.id)
        do {
            try await repository.removeLocation(id: location.id)
        } catch {
            errors.present("Couldn't Remove “\(location.displayName)”", error)
        }
        await load()
    }
}

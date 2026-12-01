import Foundation
import Observation

/// The folders the user granted access to.
@Observable
@MainActor
final class ScanLocationsModel {
    private(set) var locations: [ScanLocation] = []
    private(set) var isLoaded = false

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
    func openAllAccess() async -> [URL] {
        for location in locations {
            _ = try? await access.rootURL(for: location)
        }
        return await access.activeRoots()
    }

    func remove(_ location: ScanLocation) async {
        await access.revokeAccess(to: location.id)
        do {
            try await repository.removeLocation(id: location.id)
        } catch {
            errors.present("Couldn't Remove “\(location.displayName)”", error)
        }
        await load()
    }
}

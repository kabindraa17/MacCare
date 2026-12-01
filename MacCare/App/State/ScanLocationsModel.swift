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
    func addFolders() async -> [ScanLocation] {
        let urls = await picker.pickFolders(
            prompt: "Allow Access",
            message: "Choose folders MacCare may scan. MacCare can only read folders you choose, and it remembers them securely until you remove them in Settings.",
            startingAt: SystemPaths.realHomeDirectory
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

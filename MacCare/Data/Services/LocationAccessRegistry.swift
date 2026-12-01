import Foundation

/// Opens security-scoped access to a scan location on first use and keeps it open until the
/// location is removed or the app quits. One open handle per location keeps the system's
/// start/stop calls balanced.
actor LocationAccessRegistry: LocationAccessProviding {
    private let repository: any ScanLocationRepository
    private var active: [UUID: SecurityScopedAccess] = [:]

    init(repository: any ScanLocationRepository) {
        self.repository = repository
    }

    func rootURL(for location: ScanLocation) async throws -> URL {
        if let access = active[location.id] {
            return access.url
        }
        let access = try await repository.beginAccess(to: location)
        // Another caller may have opened access while this one was waiting.
        if let existing = active[location.id] {
            access.stop()
            return existing.url
        }
        active[location.id] = access
        return access.url
    }

    func activeRoots() -> [URL] {
        active.values.map(\.url)
    }

    func revokeAccess(to locationID: UUID) {
        active.removeValue(forKey: locationID)?.stop()
    }
}

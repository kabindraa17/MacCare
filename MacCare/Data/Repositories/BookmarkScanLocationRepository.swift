import Foundation
import os

/// Stores scan locations as security-scoped bookmarks in a JSON file inside the app container.
actor BookmarkScanLocationRepository: ScanLocationRepository {
    private let store: JSONFileStore<[ScanLocation]>
    private var cache: [ScanLocation]?

    init(storeURL: URL) {
        store = JSONFileStore(fileURL: storeURL)
    }

    func loadLocations() throws -> [ScanLocation] {
        if let cache { return cache }
        let loaded = try store.load() ?? []
        cache = loaded
        return loaded
    }

    func addLocation(for url: URL) throws -> ScanLocation {
        var all = try loadLocations()
        let path = url.standardizedFileURL.path
        if let existing = all.first(where: { $0.path == path }) {
            return existing
        }

        let bookmark: Data
        do {
            bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw MacCareError.bookmarkCreationFailed(path: path, reason: error.localizedDescription)
        }

        let location = ScanLocation(
            id: UUID(),
            displayName: FileManager.default.displayName(atPath: path),
            path: path,
            bookmarkData: bookmark,
            addedAt: Date()
        )
        all.append(location)
        try store.save(all)
        cache = all
        return location
    }

    func removeLocation(id: UUID) throws {
        var all = try loadLocations()
        all.removeAll { $0.id == id }
        try store.save(all)
        cache = all
    }

    func beginAccess(to location: ScanLocation) throws -> SecurityScopedAccess {
        var isStale = false
        let url: URL
        do {
            url = try URL(
                resolvingBookmarkData: location.bookmarkData,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            throw MacCareError.bookmarkResolutionFailed(name: location.displayName, reason: error.localizedDescription)
        }

        let access = SecurityScopedAccess(url: url)
        if !access.didStartAccessing {
            Logger.persistence.info("Security-scoped access was not started for a scan location; reads may still be permitted")
        }

        let currentPath = url.standardizedFileURL.path
        if isStale || currentPath != location.path {
            refreshBookmark(for: location, resolvedURL: url, path: currentPath)
        }
        return access
    }

    /// Re-creates a stale bookmark, or one whose folder moved. A failure here is logged but doesn't
    /// block the current scan, because the resolved URL still works for this session.
    private func refreshBookmark(for location: ScanLocation, resolvedURL: URL, path: String) {
        do {
            var all = try loadLocations()
            guard let index = all.firstIndex(where: { $0.id == location.id }) else { return }
            all[index].bookmarkData = try resolvedURL.bookmarkData(
                options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil
            )
            all[index].path = path
            all[index].displayName = FileManager.default.displayName(atPath: path)
            try store.save(all)
            cache = all
        } catch {
            Logger.persistence.error("Refreshing a stale bookmark failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

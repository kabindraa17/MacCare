import Foundation
import os

/// Keeps the user's settings in a JSON file.
actor FilePreferencesRepository: PreferencesRepository, ProtectedFoldersProviding {
    private let store: JSONFileStore<UserPreferences>
    private var cache: UserPreferences?

    init(storeURL: URL) {
        store = JSONFileStore(fileURL: storeURL)
    }

    func load() throws -> UserPreferences {
        if let cache { return cache }
        let loaded = try store.load() ?? UserPreferences()
        cache = loaded
        return loaded
    }

    func save(_ preferences: UserPreferences) throws {
        // Update the cache first, so the cleanup engine honors a newly protected folder even if
        // the file couldn't be written.
        cache = preferences
        try store.save(preferences)
    }

    func protectedFolders() -> [String] {
        do {
            return try load().protectedFolders
        } catch {
            Logger.persistence.error("Reading protected folders failed: \(error.localizedDescription, privacy: .public)")
            return cache?.protectedFolders ?? []
        }
    }
}

/// Keeps settings in memory only. Used where nothing should be written to disk.
actor InMemoryPreferencesRepository: PreferencesRepository, ProtectedFoldersProviding {
    private var preferences: UserPreferences

    init(_ preferences: UserPreferences = UserPreferences()) {
        self.preferences = preferences
    }

    func load() -> UserPreferences { preferences }
    func save(_ preferences: UserPreferences) { self.preferences = preferences }
    func protectedFolders() -> [String] { preferences.protectedFolders }
}

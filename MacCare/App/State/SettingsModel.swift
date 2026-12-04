import Foundation
import Observation

/// The user's settings, loaded at launch and saved whenever they change.
@Observable
@MainActor
final class SettingsModel {
    private(set) var preferences = UserPreferences()
    private(set) var isLoaded = false

    /// Called after the preferences change, with the previous value.
    @ObservationIgnored var onChange: ((_ old: UserPreferences) -> Void)?

    private let repository: any PreferencesRepository
    private let errors: ErrorCenter
    /// Saves run one after another, so an older value never overwrites a newer one.
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(repository: any PreferencesRepository, errors: ErrorCenter) {
        self.repository = repository
        self.errors = errors
    }

    func load() async {
        do {
            preferences = try await repository.load()
        } catch {
            errors.present("Couldn't Load Settings", error)
        }
        isLoaded = true
    }

    /// Changes the preferences and saves them.
    func update(_ change: (inout UserPreferences) -> Void) {
        var updated = preferences
        change(&updated)
        guard updated != preferences else { return }
        let old = preferences
        preferences = updated
        onChange?(old)

        let previous = saveTask
        let repository = repository
        let errors = errors
        saveTask = Task {
            await previous?.value
            do {
                try await repository.save(updated)
            } catch {
                errors.present("Couldn't Save Settings", error)
            }
        }
    }

    /// Resets every setting. The welcome guide stays seen: resetting isn't starting over.
    func resetToDefaults() {
        update { preferences in
            let hasSeenWelcome = preferences.hasSeenWelcome
            preferences = UserPreferences()
            preferences.hasSeenWelcome = hasSeenWelcome
        }
    }

    /// Waits for pending saves. Used by tests.
    func waitForSaves() async {
        await saveTask?.value
    }

    // MARK: - Folder lists

    func addExcludedFolders(_ urls: [URL]) {
        update { preferences in
            for url in urls { FolderList.add(url.path, to: &preferences.excludedFolders) }
        }
    }

    func removeExcludedFolder(_ path: String) {
        update { $0.excludedFolders.removeAll { $0 == path } }
    }

    func addProtectedFolders(_ urls: [URL]) {
        update { preferences in
            for url in urls { FolderList.add(url.path, to: &preferences.protectedFolders) }
        }
    }

    func removeProtectedFolder(_ path: String) {
        update { $0.protectedFolders.removeAll { $0 == path } }
    }
}

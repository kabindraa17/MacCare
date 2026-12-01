import Foundation

/// Keeps cleanup records in a JSON file, newest first. Retention settings arrive in Phase 5.
/// Until then, the oldest records are dropped past `maxStored`.
actor FileCleanupHistoryRepository: CleanupHistoryRepository {
    private let store: JSONFileStore<[CleanupRecord]>
    private let maxStored: Int
    private var cache: [CleanupRecord]?

    init(storeURL: URL, maxStored: Int = 20_000) {
        store = JSONFileStore(fileURL: storeURL)
        self.maxStored = maxStored
    }

    func loadAll() throws -> [CleanupRecord] {
        if let cache { return cache }
        let loaded = try store.load() ?? []
        cache = loaded
        return loaded
    }

    func append(_ records: [CleanupRecord]) throws {
        guard !records.isEmpty else { return }
        var all = try loadAll()
        all.insert(contentsOf: records, at: 0)
        if all.count > maxStored {
            all.removeLast(all.count - maxStored)
        }
        try store.save(all)
        cache = all
    }
}

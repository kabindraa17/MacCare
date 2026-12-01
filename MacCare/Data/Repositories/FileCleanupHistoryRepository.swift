import Foundation

/// Keeps cleanup records in a JSON file, newest first. Records older than the retention period
/// chosen in Settings are removed by `removeRecords(before:)`. Past `maxStored`, the oldest records
/// are dropped as well.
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
        try write(all)
    }

    func markRestored(_ ids: Set<UUID>, on date: Date) throws {
        guard !ids.isEmpty else { return }
        var all = try loadAll()
        var changed = false
        for index in all.indices where ids.contains(all[index].id) && all[index].restoredDate == nil {
            all[index].restoredDate = date
            changed = true
        }
        if changed { try write(all) }
    }

    @discardableResult
    func removeRecords(before date: Date) throws -> Int {
        let all = try loadAll()
        let kept = all.filter { $0.date >= date }
        let removed = all.count - kept.count
        if removed > 0 { try write(kept) }
        return removed
    }

    func removeAll() throws {
        try write([])
    }

    private func write(_ records: [CleanupRecord]) throws {
        try store.save(records)
        cache = records
    }
}

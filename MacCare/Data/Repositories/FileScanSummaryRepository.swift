import Foundation

/// Keeps the most recent scan summaries in a JSON file, newest first.
actor FileScanSummaryRepository: ScanSummaryRepository {
    private let store: JSONFileStore<[ScanSummary]>
    private let maxStored: Int
    private var cache: [ScanSummary]?

    init(storeURL: URL, maxStored: Int = 50) {
        store = JSONFileStore(fileURL: storeURL)
        self.maxStored = maxStored
    }

    func loadRecent() throws -> [ScanSummary] {
        if let cache { return cache }
        let loaded = try store.load() ?? []
        cache = loaded
        return loaded
    }

    func save(_ summary: ScanSummary) throws {
        var all = try loadRecent()
        all.removeAll { $0.id == summary.id }
        all.insert(summary, at: 0)
        if all.count > maxStored {
            all.removeLast(all.count - maxStored)
        }
        try store.save(all)
        cache = all
    }
}

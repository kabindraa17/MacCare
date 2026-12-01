import Foundation

/// Keeps the newest few folder snapshots of each scan location in a JSON file.
actor FileFolderSnapshotRepository: FolderSnapshotRepository {
    /// How many snapshots of each location are kept, and how many in all.
    static let defaultPerLocation = 3
    static let defaultMaxStored = 30

    private let store: JSONFileStore<[FolderSnapshot]>
    private let perLocation: Int
    private let maxStored: Int
    private var cache: [FolderSnapshot]?

    /// Keeps `perLocation` snapshots of each location, and `maxStored` in all.
    init(storeURL: URL, perLocation: Int = defaultPerLocation, maxStored: Int = defaultMaxStored) {
        store = JSONFileStore(fileURL: storeURL)
        self.perLocation = perLocation
        self.maxStored = maxStored
    }

    func snapshots(for locationID: UUID) throws -> [FolderSnapshot] {
        try all().filter { $0.locationID == locationID }
    }

    func save(_ snapshot: FolderSnapshot) throws {
        var snapshots = try all()
        snapshots.removeAll { $0.id == snapshot.id }
        snapshots.insert(snapshot, at: 0)
        snapshots = Self.trimmed(snapshots, perLocation: perLocation, maxStored: maxStored)
        try store.save(snapshots)
        cache = snapshots
    }

    private func all() throws -> [FolderSnapshot] {
        if let cache { return cache }
        let loaded = try store.load() ?? []
        cache = loaded
        return loaded
    }

    /// Newest first, at most `perLocation` of each location and `maxStored` in all.
    static func trimmed(_ snapshots: [FolderSnapshot], perLocation: Int, maxStored: Int) -> [FolderSnapshot] {
        var counts: [UUID?: Int] = [:]
        var kept: [FolderSnapshot] = []
        for snapshot in snapshots.sorted(by: { $0.scannedAt > $1.scannedAt }) where kept.count < maxStored {
            let count = counts[snapshot.locationID, default: 0]
            guard count < perLocation else { continue }
            counts[snapshot.locationID] = count + 1
            kept.append(snapshot)
        }
        return kept
    }
}

/// Keeps folder snapshots in memory only, with the same limits as the file repository. Used by
/// tests and wherever nothing should be written.
actor InMemoryFolderSnapshotRepository: FolderSnapshotRepository {
    private var snapshots: [FolderSnapshot] = []
    private let perLocation: Int
    private let maxStored: Int

    init(
        perLocation: Int = FileFolderSnapshotRepository.defaultPerLocation,
        maxStored: Int = FileFolderSnapshotRepository.defaultMaxStored
    ) {
        self.perLocation = perLocation
        self.maxStored = maxStored
    }

    func snapshots(for locationID: UUID) -> [FolderSnapshot] {
        snapshots.filter { $0.locationID == locationID }
    }

    func save(_ snapshot: FolderSnapshot) {
        snapshots.removeAll { $0.id == snapshot.id }
        snapshots.insert(snapshot, at: 0)
        snapshots = FileFolderSnapshotRepository.trimmed(snapshots, perLocation: perLocation, maxStored: maxStored)
    }
}

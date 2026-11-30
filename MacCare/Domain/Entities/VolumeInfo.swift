import Foundation

/// Capacity information for a volume, as reported by macOS.
struct VolumeInfo: Sendable, Equatable {
    let name: String
    let formatDescription: String?
    let totalCapacity: Int64
    /// Free space right now (`volumeAvailableCapacityKey`).
    let availableCapacity: Int64
    /// Space available for important work, including purgeable space macOS can reclaim on demand
    /// (`volumeAvailableCapacityForImportantUsageKey`). `nil` when macOS doesn't report it.
    let availableForImportantUsage: Int64?

    var usedCapacity: Int64 { max(0, totalCapacity - availableCapacity) }

    /// Purgeable space estimated by macOS (iCloud-optimized files, caches, local snapshots, and so on).
    /// It counts as "used" but macOS frees it automatically when needed.
    var estimatedPurgeable: Int64? {
        guard let important = availableForImportantUsage else { return nil }
        return min(usedCapacity, max(0, important - availableCapacity))
    }
}

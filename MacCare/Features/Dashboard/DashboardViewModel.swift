import Foundation
import Observation
import os

@Observable
@MainActor
final class DashboardViewModel {
    enum VolumeState: Equatable {
        case loading
        case loaded(VolumeInfo)
        case failed(String)
    }

    struct CategorySlice: Identifiable, Equatable {
        let category: FileCategory
        let bytes: Int64
        let fraction: Double
        var id: FileCategory { category }
    }

    /// Items MacCare moved to the Trash in the last 30 days.
    struct CleanupActivity: Equatable {
        let itemCount: Int
        let bytes: Int64
        let lastDate: Date?
    }

    private(set) var volume: VolumeState = .loading
    private(set) var cleanupActivity: CleanupActivity?
    private let volumeInfo: any VolumeInfoProviding
    private let history: any CleanupHistoryRepository

    init(volumeInfo: any VolumeInfoProviding, history: any CleanupHistoryRepository) {
        self.volumeInfo = volumeInfo
        self.history = history
    }

    func loadCleanupActivity(now: Date = Date()) async {
        do {
            let records = try await history.loadAll()
            cleanupActivity = Self.activity(from: records, now: now)
        } catch {
            Logger.persistence.error("Loading cleanup history failed: \(error.localizedDescription, privacy: .public)")
            cleanupActivity = nil
        }
    }

    static func activity(from records: [CleanupRecord], now: Date) -> CleanupActivity {
        let cutoff = now.addingTimeInterval(-30 * 86_400)
        let recent = records.filter { $0.status == .trashed && $0.date >= cutoff }
        return CleanupActivity(
            itemCount: recent.count,
            bytes: recent.reduce(0) { $0 + $1.allocatedSize },
            lastDate: recent.map(\.date).max()
        )
    }

    func refresh() {
        do {
            volume = .loaded(try volumeInfo.volumeInfo(for: SystemPaths.startupVolume))
        } catch {
            volume = .failed(error.localizedDescription)
        }
    }

    /// Category breakdown of the files in a scan, largest first, with empty categories removed.
    static func categorySlices(from summary: ScanSummary) -> [CategorySlice] {
        let totals = summary.statistics.categoryAllocatedBytes.filter { $0.value > 0 }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return totals
            .map { CategorySlice(category: $0.key, bytes: $0.value, fraction: Double($0.value) / Double(sum)) }
            .sorted { $0.bytes > $1.bytes }
    }
}

import Foundation
import Observation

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

    private(set) var volume: VolumeState = .loading
    private let volumeInfo: any VolumeInfoProviding

    init(volumeInfo: any VolumeInfoProviding) {
        self.volumeInfo = volumeInfo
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

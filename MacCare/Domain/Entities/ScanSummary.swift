import Foundation

/// A compact, persistable record of a completed scan. The dashboard uses it across launches
/// without holding a full file tree in memory.
struct ScanSummary: Codable, Sendable, Identifiable, Equatable {
    struct Item: Codable, Sendable, Equatable, Identifiable {
        var id: String { name }
        let name: String
        let allocatedSize: Int64
        let isDirectory: Bool
    }

    let id: UUID
    let locationID: UUID?
    let rootPath: String
    let rootName: String
    let scannedAt: Date
    let durationSeconds: Double
    let allocatedSize: Int64
    let logicalSize: Int64
    let statistics: ScanStatistics
    let issueCount: Int
    let largeFileThreshold: Int64
    /// The largest direct children of the scan root.
    let largestItems: [Item]

    init(result: ScanResult, locationID: UUID?, largestItemLimit: Int = 8) {
        id = result.id
        self.locationID = locationID
        rootPath = result.rootURL.path
        rootName = result.root.name
        scannedAt = result.startedAt
        durationSeconds = result.duration.timeInterval
        allocatedSize = result.root.allocatedSize
        logicalSize = result.root.logicalSize
        statistics = result.statistics
        issueCount = result.totalIssueCount
        largeFileThreshold = result.options.largeFileThreshold
        largestItems = result.root.children
            .sorted(by: FileNode.largestFirst)
            .prefix(largestItemLimit)
            .map { Item(name: $0.name, allocatedSize: $0.allocatedSize, isDirectory: $0.isContainer) }
    }
}

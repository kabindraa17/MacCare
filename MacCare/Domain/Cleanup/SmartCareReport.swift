import Foundation

/// One summary of what can be cleaned in a scan result: junk, developer files and large files.
///
/// Built from the scan tree alone, like the reports it combines, so it reads nothing from disk.
/// Duplicates aren't included, because finding them means reading file contents.
struct SmartCareReport: Sendable {
    let resultID: UUID
    let generatedAt: Date
    let junk: RuleCleanupReport
    let developer: RuleCleanupReport
    /// The largest files, largest first. Files already listed as junk or developer files, or
    /// inside an item that is, are left out so nothing is counted twice.
    let largeFiles: [LargeOldFilesReport.Row]
    /// Large files that matched in total, before the row limit.
    let largeFileCount: Int
    let largeFileBytes: Int64

    /// How many large files are listed.
    static let largeFileLimit = 10
    /// What Smart Care counts as a large file, whatever Large & Old Files is set to. "Show All"
    /// opens Large & Old Files with these criteria, so both list the same files.
    static let largeFileCriteria = LargeOldFilesCriteria()

    /// Junk and developer items, as found by their rules.
    var ruleItems: [RuleCleanupReport.Item] { junk.items + developer.items }

    /// Items rated Safe. Smart Care checks these for you.
    var recommendedItems: [RuleCleanupReport.Item] { ruleItems.filter { $0.safety == .safe } }
    var recommendedBytes: Int64 { recommendedItems.reduce(0) { $0 + $1.allocatedSize } }

    /// Items rated Review or Caution, which are listed but left unchecked.
    var reviewItems: [RuleCleanupReport.Item] { ruleItems.filter { $0.safety != .safe } }
    var reviewBytes: Int64 { reviewItems.reduce(0) { $0 + $1.allocatedSize } }

    var isEmpty: Bool { ruleItems.isEmpty && largeFiles.isEmpty }

    /// Folders the junk and developer rules look in that the scan didn't include.
    var unscannedLocations: [String] {
        Array(Set(junk.unscannedLocations + developer.unscannedLocations)).sorted()
    }

    /// Builds the report on a background thread. Checks for cancellation as it goes.
    @concurrent
    static func build(result: ScanResult, homeDirectory: URL, now: Date = Date()) async throws -> SmartCareReport {
        try make(result: result, homeDirectory: homeDirectory, now: now)
    }

    static func make(result: ScanResult, homeDirectory: URL, now: Date = Date()) throws -> SmartCareReport {
        let junk = try RuleCleanupReport.make(
            result: result,
            rules: CleanupRuleSet.junk,
            homeDirectory: homeDirectory,
            claimedElsewhere: CleanupRuleSet.developer,
            now: now
        )
        try Task.checkCancellation()
        let developer = try RuleCleanupReport.make(
            result: result,
            rules: CleanupRuleSet.developer,
            homeDirectory: homeDirectory,
            now: now
        )
        try Task.checkCancellation()

        // Every match, not just the first rows, so the totals are complete. Files of 100 MB or
        // more are few, so listing all of them is quick.
        let index = try ScanFileIndex.make(from: result)
        let large = try LargeOldFilesReport.make(index: index, criteria: largeFileCriteria, now: now, rowLimit: .max)
        let claimed = Set((junk.items + developer.items).map(\.path))
        let unclaimed = large.rows.filter { !PathNormalizer.isAtOrInside($0.path, anyOf: claimed) }

        return SmartCareReport(
            resultID: result.id,
            generatedAt: now,
            junk: junk,
            developer: developer,
            largeFiles: Array(unclaimed.prefix(largeFileLimit)),
            largeFileCount: unclaimed.count,
            largeFileBytes: unclaimed.reduce(0) { $0 + $1.allocatedSize }
        )
    }
}

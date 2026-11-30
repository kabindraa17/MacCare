import Foundation
import Testing
@testable import MacCare

@Suite("Models")
struct ModelTests {
    private func leaf(_ name: String, _ size: Int64, kind: FileNode.Kind = .file) -> FileNode {
        .leaf(name: name, kind: kind, category: .other, flags: [], logicalSize: size, allocatedSize: size, modificationDate: nil)
    }

    @Test("Container nodes aggregate sizes and counts from children")
    func containerAggregation() {
        let inner = FileNode.container(
            name: "inner", kind: .directory, category: .other, flags: [], modificationDate: nil,
            children: [leaf("a", 10), leaf("b", 20)]
        )
        let root = FileNode.container(
            name: "root", kind: .directory, category: .other, flags: [], modificationDate: nil,
            children: [inner, leaf("c", 5)]
        )

        #expect(root.logicalSize == 35)
        #expect(root.allocatedSize == 35)
        #expect(root.fileCount == 3)
        #expect(root.directoryCount == 1)
        #expect(inner.directoryCount == 0)
    }

    @Test("Summaries keep the largest top-level items in order, up to the limit")
    func summaryLargestItems() {
        let root = FileNode.container(
            name: "root", kind: .directory, category: .other, flags: [], modificationDate: nil,
            children: [leaf("big", 300), leaf("mid", 200), leaf("small", 100)].sorted(by: FileNode.largestFirst)
        )
        let result = ScanResult(
            rootURL: URL(filePath: "/tmp/root"), root: root, startedAt: Date(), duration: .seconds(2),
            issues: [], totalIssueCount: 0, statistics: ScanStatistics(), options: ScanOptions()
        )

        let summary = ScanSummary(result: result, locationID: nil, largestItemLimit: 2)

        #expect(summary.largestItems.map(\.name) == ["big", "mid"])
        #expect(summary.allocatedSize == 600)
        #expect(summary.durationSeconds == 2)
        #expect(summary.id == result.id)
    }

    @Test("Volume purgeable estimate is never negative or larger than used space")
    func volumePurgeable() {
        let normal = VolumeInfo(name: "D", formatDescription: nil, totalCapacity: 1_000, availableCapacity: 300, availableForImportantUsage: 450)
        #expect(normal.usedCapacity == 700)
        #expect(normal.estimatedPurgeable == 150)

        let inconsistent = VolumeInfo(name: "D", formatDescription: nil, totalCapacity: 1_000, availableCapacity: 300, availableForImportantUsage: 100)
        #expect(inconsistent.estimatedPurgeable == 0)

        let unknown = VolumeInfo(name: "D", formatDescription: nil, totalCapacity: 1_000, availableCapacity: 300, availableForImportantUsage: nil)
        #expect(unknown.estimatedPurgeable == nil)
    }

    @Test("Errors are mapped to issue kinds", arguments: [
        (NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError), ScanIssue.Kind.permissionDenied),
        (NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)), .permissionDenied),
        (NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError), .vanished),
        (NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                 userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))]), .permissionDenied),
        (NSError(domain: "Other", code: 1), .other),
    ])
    func issueKindMapping(error: NSError, expected: ScanIssue.Kind) {
        #expect(ScanIssue.Kind.classify(error) == expected)
    }

    @Test("Dashboard category slices drop empty categories and sort largest first")
    @MainActor
    func categorySlices() {
        var statistics = ScanStatistics()
        statistics.categoryAllocatedBytes = [.images: 100, .video: 300, .audio: 0]
        let root = FileNode.container(name: "r", kind: .directory, category: .other, flags: [], modificationDate: nil, children: [])
        let result = ScanResult(
            rootURL: URL(filePath: "/tmp/r"), root: root, startedAt: Date(), duration: .zero,
            issues: [], totalIssueCount: 0, statistics: statistics, options: ScanOptions()
        )

        let slices = DashboardViewModel.categorySlices(from: ScanSummary(result: result, locationID: nil))

        #expect(slices.map(\.category) == [.video, .images])
        #expect(slices.first?.fraction == 0.75)
    }

    @Test("Reads capacity for the startup volume")
    func volumeInfoService() throws {
        let info = try VolumeInfoService().volumeInfo(for: SystemPaths.startupVolume)
        #expect(info.totalCapacity > 0)
        #expect(info.availableCapacity <= info.totalCapacity)
    }
}

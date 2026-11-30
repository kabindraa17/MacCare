import Foundation
import Testing
@testable import MacCare

@Suite("Persistence")
struct PersistenceTests {
    @Test("JSON store returns nil for a missing file and round-trips values")
    func jsonRoundTrip() throws {
        let tmp = try TemporaryDirectory()
        let store = JSONFileStore<[String]>(fileURL: tmp.path("sub/values.json"))

        #expect(try store.load() == nil)
        try store.save(["a", "b"])
        #expect(try store.load() == ["a", "b"])
    }

    @Test("An unreadable store file is moved aside, not deleted")
    func corruptFileQuarantined() throws {
        let tmp = try TemporaryDirectory()
        let fileURL = tmp.path("values.json")
        try Data("not json".utf8).write(to: fileURL)
        let store = JSONFileStore<[String]>(fileURL: fileURL)

        #expect(throws: MacCareError.self) { try store.load() }
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
        #expect(leftovers.contains { $0.hasPrefix("values.corrupt-") })
        #expect(try store.load() == nil)
    }

    @Test("Bookmarked locations persist, de-duplicate, resolve, and can be removed")
    func bookmarkRepository() async throws {
        let tmp = try TemporaryDirectory()
        let folder = try tmp.makeDirectory("Scannable")
        let storeURL = tmp.path("locations.json")

        let repository = BookmarkScanLocationRepository(storeURL: storeURL)
        let added = try await repository.addLocation(for: folder)
        let again = try await repository.addLocation(for: folder)
        #expect(added.id == again.id)

        // A fresh instance reads from disk.
        let reloaded = BookmarkScanLocationRepository(storeURL: storeURL)
        let locations = try await reloaded.loadLocations()
        #expect(locations.count == 1)

        let access = try await reloaded.beginAccess(to: try #require(locations.first))
        defer { access.stop() }
        #expect(access.url.standardizedFileURL.path == folder.standardizedFileURL.path)

        try await reloaded.removeLocation(id: added.id)
        #expect(try await BookmarkScanLocationRepository(storeURL: storeURL).loadLocations().isEmpty)
    }

    @Test("Summary repository keeps newest first and respects its limit")
    func summaryRepository() async throws {
        let tmp = try TemporaryDirectory()
        let repository = FileScanSummaryRepository(storeURL: tmp.path("summaries.json"), maxStored: 2)

        let summaries = (0..<3).map { index in
            let root = FileNode.container(name: "r\(index)", kind: .directory, category: .other, flags: [], modificationDate: nil, children: [])
            let result = ScanResult(
                rootURL: URL(filePath: "/tmp/r\(index)"), root: root, startedAt: Date(), duration: .zero,
                issues: [], totalIssueCount: 0, statistics: ScanStatistics(), options: ScanOptions()
            )
            return ScanSummary(result: result, locationID: nil)
        }
        for summary in summaries {
            try await repository.save(summary)
        }

        let loaded = try await FileScanSummaryRepository(storeURL: tmp.path("summaries.json")).loadRecent()
        #expect(loaded.map(\.rootName) == ["r2", "r1"])
    }
}

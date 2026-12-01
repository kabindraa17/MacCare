import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MacCare

// MARK: - Fixtures

private enum Scene {
    case gradientWithDisk
    case stripes

    func value(u: Double, v: Double) -> Double {
        switch self {
        case .gradientWithDisk:
            let inDisk = (u - 0.3) * (u - 0.3) + (v - 0.4) * (v - 0.4) < 0.03
            return inDisk ? 235 : 40 + 150 * u
        case .stripes:
            return 128 + 90 * sin(u * 3 * .pi)
        }
    }
}

private func makeImage(_ scene: Scene, width: Int, height: Int, brightness: Double = 0) -> CGImage {
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let level = UInt8(max(0, min(255, scene.value(u: Double(x) / Double(width), v: Double(y) / Double(height)) + brightness)))
            let offset = (y * width + x) * 4
            pixels[offset] = level
            pixels[offset + 1] = level
            pixels[offset + 2] = level
        }
    }
    return pixels.withUnsafeMutableBytes { buffer in
        CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!.makeImage()!
    }
}

@discardableResult
private func writeImage(_ image: CGImage, _ relativePath: String, in tmp: TemporaryDirectory, type: UTType = .png) throws -> URL {
    let url = tmp.url.appending(path: relativePath)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return url
}

private func scan(_ root: URL) async throws -> ScanResult {
    try await FileSystemScanner().scan(root: root, options: ScanOptions(), progress: { _ in })
}

private func fingerprint(_ hash: UInt64, _ width: Int = 100, _ height: Int = 100) -> ImageFingerprint {
    ImageFingerprint(hash: hash, pixelWidth: width, pixelHeight: height)
}

// MARK: - Grouping

@Suite("Similar photo grouping")
struct SimilarPhotoGroupingTests {
    @Test func groupsFingerprintsWithinTheDistance() throws {
        let base: UInt64 = 0xF0F0_F0F0_0F0F_0F0F
        let clusters = try SimilarPhotoGrouping.clusters(
            of: [fingerprint(base), fingerprint(base ^ 0b111), fingerprint(~base), fingerprint(base ^ 0b1)],
            maximumDistance: 4
        )
        #expect(clusters == [[0, 1, 3]])
    }

    @Test func everyPhotoIsCloseToTheOneKept() throws {
        // 0 is like 1 and 1 is like 2, but 0 and 2 differ by 8 bits, as at the ends of a slowly
        // changing series. 2 isn't grouped with 0, so it's never checked to keep 0.
        let clusters = try SimilarPhotoGrouping.clusters(
            of: [fingerprint(0xFF00), fingerprint(0xFF00 ^ 0xF), fingerprint(0xFF00 ^ 0xFF)],
            maximumDistance: 4
        )
        #expect(clusters == [[0, 1]])
    }

    @Test func groupsAreBuiltAroundTheBestPhoto() throws {
        // The best photo (most pixels) is in the middle of the chain, so both ends join it.
        let tmp = try TemporaryDirectory()
        let candidates = ["a.png", "b.png", "c.png"].map {
            SimilarPhotoCandidate(path: tmp.path($0).path, node: .leaf(name: $0, kind: .file, category: .images, flags: [], logicalSize: 1, allocatedSize: 1, modificationDate: nil), isHidden: false)
        }
        var criteria = SimilarPhotoCriteria()
        criteria.similarity = .nearlyIdentical
        let report = try SimilarPhotoReport(
            resultID: UUID(), criteria: criteria, generatedAt: Date(), candidates: candidates,
            outcome: SimilarPhotoOutcome(fingerprints: [fingerprint(0xFF00, 100, 100), fingerprint(0xFF00 ^ 0xF0, 400, 400), fingerprint(0xFF00 ^ 0xFF, 100, 100)])
        )
        #expect(report.groups.count == 1)
        #expect(report.groups.first?.best.name == "b.png")
        #expect(report.groups.first?.photos.count == 3)
    }

    @Test func groupingCanBeStopped() async {
        let fingerprints = (0..<2_000).map { fingerprint(UInt64($0) &* 0x9E37_79B9_7F4A_7C15) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try SimilarPhotoGrouping.clusters(of: fingerprints, maximumDistance: 10)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func removingAFolderRemovesThePhotosInIt() throws {
        let paths = ["/p/Trip/a.png", "/p/Trip/b.png", "/p/Home/c.png", "/p/Home/d.png"]
        let candidates = paths.map {
            SimilarPhotoCandidate(path: $0, node: .leaf(name: ($0 as NSString).lastPathComponent, kind: .file, category: .images, flags: [], logicalSize: 1, allocatedSize: 1, modificationDate: nil), isHidden: false)
        }
        let (trip, home): (UInt64, UInt64) = (0xFFFF_0000_FFFF_0000, 0x0000_FFFF_0000_FFFF)
        let report = try SimilarPhotoReport(
            resultID: UUID(), criteria: SimilarPhotoCriteria(), generatedAt: Date(), candidates: candidates,
            outcome: SimilarPhotoOutcome(fingerprints: [fingerprint(trip, 400, 400), fingerprint(trip ^ 1), fingerprint(home, 400, 400), fingerprint(home ^ 1)])
        )
        #expect(report.groups.count == 2)
        let updated = report.removing(paths: ["/p/Trip"])
        #expect(updated.groups.count == 1)
        #expect(updated.groups.first?.best.path == "/p/Home/c.png")
        #expect(report.removing(paths: ["/p/Tri"]).groups.count == 2, "A name that only starts the same isn't a parent folder")
    }

    @Test func featurelessImagesAreNeverGrouped() throws {
        let tmp = try TemporaryDirectory()
        let candidates = ["a.png", "b.png"].map {
            SimilarPhotoCandidate(path: tmp.path($0).path, node: .leaf(name: $0, kind: .file, category: .images, flags: [], logicalSize: 1, allocatedSize: 1, modificationDate: nil), isHidden: false)
        }
        let report = try SimilarPhotoReport(
            resultID: UUID(), criteria: SimilarPhotoCriteria(), generatedAt: Date(),
            candidates: candidates, outcome: SimilarPhotoOutcome(fingerprints: [fingerprint(0), fingerprint(0)])
        )
        #expect(report.groups.isEmpty, "Blank images all hash to 0, but that doesn't make them alike")
    }

    @Test func bestPhotoHasTheMostPixelsThenTheLargestFile() {
        func photo(_ name: String, _ width: Int, _ size: Int64) -> SimilarPhoto {
            SimilarPhoto(
                path: "/p/\(name)",
                node: .leaf(name: name, kind: .file, category: .images, flags: [], logicalSize: size, allocatedSize: size, modificationDate: nil),
                isHidden: false,
                fingerprint: fingerprint(1, width, width)
            )
        }
        let group = SimilarPhotoGroup(photos: [photo("small.jpg", 100, 900), photo("big.jpg", 400, 100), photo("big-heavier.jpg", 400, 500)])
        #expect(group.photos.map(\.name) == ["big-heavier.jpg", "big.jpg", "small.jpg"])
        #expect(group.extraBytes == 1_000)
    }
}

// MARK: - Fingerprints of real images

@Suite("Similar photo finder")
struct SimilarPhotoFinderTests {
    @Test func resizedAndBrightenedCopiesLookAlike() throws {
        let original = try #require(SimilarPhotoFinder.differenceHash(of: makeImage(.gradientWithDisk, width: 800, height: 600)))
        let resized = try #require(SimilarPhotoFinder.differenceHash(of: makeImage(.gradientWithDisk, width: 320, height: 240, brightness: 15)))
        let different = try #require(SimilarPhotoFinder.differenceHash(of: makeImage(.stripes, width: 800, height: 600)))

        let alike = fingerprint(original).distance(to: fingerprint(resized))
        let unlike = fingerprint(original).distance(to: fingerprint(different))
        #expect(alike <= SimilarPhotoCriteria.Similarity.nearlyIdentical.maximumDistance)
        #expect(unlike > SimilarPhotoCriteria.Similarity.similar.maximumDistance)
    }

    @Test func readsDimensionsAndSkipsFilesThatAreNotImages() async throws {
        let tmp = try TemporaryDirectory()
        let png = try writeImage(makeImage(.stripes, width: 640, height: 480), "a.png", in: tmp)
        let jpeg = try writeImage(makeImage(.stripes, width: 320, height: 240), "b.jpg", in: tmp, type: .jpeg)
        let fake = try tmp.makeFile("c.jpg", size: 4_000)

        let candidates = [png, jpeg, fake].map {
            SimilarPhotoCandidate(path: $0.path, node: .leaf(name: $0.lastPathComponent, kind: .file, category: .images, flags: [], logicalSize: 1, allocatedSize: 1, modificationDate: nil), isHidden: false)
        }
        let outcome = try await SimilarPhotoFinder(concurrency: 2).fingerprints(of: candidates) { _ in }

        #expect(outcome.fingerprints[0]?.pixelWidth == 640)
        #expect(outcome.fingerprints[0]?.pixelHeight == 480)
        #expect(outcome.fingerprints[1]?.pixelWidth == 320)
        #expect(outcome.fingerprints[2] == nil)
        #expect(outcome.unreadableCount == 1)
    }

    @Test func candidatesAreImagesThatPassTheFilters() async throws {
        let tmp = try TemporaryDirectory()
        try writeImage(makeImage(.stripes, width: 400, height: 300), "Pictures/photo.png", in: tmp)
        try writeImage(makeImage(.stripes, width: 400, height: 300), "Library/Caches/art.png", in: tmp)
        try writeImage(makeImage(.stripes, width: 400, height: 300), ".hidden/photo.png", in: tmp)
        try tmp.makeFile("Pictures/notes.txt", size: 90_000)
        let result = try await scan(tmp.url)

        var criteria = SimilarPhotoCriteria()
        criteria.minimumSize = 1
        let names = try await criteria.buildCandidates(from: result, homeDirectory: tmp.url).map { ($0.path as NSString).lastPathComponent }
        #expect(names == ["photo.png"], "Library, hidden and non-image files are left out by default")

        criteria.includeLibrary = true
        criteria.includeHidden = true
        let all = try await criteria.buildCandidates(from: result, homeDirectory: tmp.url)
        #expect(all.count == 3)
    }
}

// MARK: - View model

@Suite("Similar photos view model")
@MainActor
struct SimilarPhotosViewModelTests {
    @Test func findsGroupsChecksAllButTheBestAndUpdatesAfterRemoval() async throws {
        let tmp = try TemporaryDirectory()
        try writeImage(makeImage(.gradientWithDisk, width: 800, height: 600), "Pictures/beach.png", in: tmp)
        try writeImage(makeImage(.gradientWithDisk, width: 400, height: 300, brightness: 10), "Pictures/beach small.png", in: tmp)
        try writeImage(makeImage(.gradientWithDisk, width: 200, height: 150), "Downloads/beach tiny.png", in: tmp)
        try writeImage(makeImage(.stripes, width: 800, height: 600), "Pictures/stripes.png", in: tmp)
        let result = try await scan(tmp.url)

        let selection = FileSelectionModel()
        let model = SimilarPhotosViewModel(selection: selection, finder: SimilarPhotoFinder(), homeDirectory: tmp.path("home"))
        model.criteria.minimumSize = 1
        model.start(for: result)
        await model.waitForSearch()

        let report = try #require(model.report)
        #expect(report.groups.count == 1)
        let group = try #require(report.groups.first)
        #expect(group.photos.count == 3)
        #expect(group.best.name == "beach.png", "The largest version is the best")
        #expect(selection.isEmpty, "Nothing is checked automatically")

        model.checkAllButBest()
        #expect(selection.count == 2)
        #expect(!selection.isSelected(group.best.path))

        // The review explains that similar isn't identical.
        let advice = model.advice(for: selection.allItems)
        #expect(advice.notes.count == 1)
        let everything = model.advice(for: group.photos.map(\.selectedItem))
        #expect(everything.notes.contains { $0.contains("every photo in 1 group") })

        // Another module trashes two of the three: one photo can't be "similar" on its own.
        model.itemsWereRemoved(Array(group.others.map(\.path)))
        #expect(model.report?.groups.isEmpty == true)
        #expect(selection.isEmpty)
    }

    @Test func aSearchStoppedByANewScanLeavesNoTrace() async throws {
        let tmp = try TemporaryDirectory()
        try writeImage(makeImage(.gradientWithDisk, width: 800, height: 600), "beach.png", in: tmp)
        let result = try await scan(tmp.url)
        let model = SimilarPhotosViewModel(selection: FileSelectionModel(), finder: SimilarPhotoFinder(), homeDirectory: tmp.path("home"))
        var announcements: [String] = []
        model.announce = { announcements.append($0) }
        model.criteria.minimumSize = 1

        model.start(for: result)
        model.reset()
        await model.waitForSearch()

        guard case .idle = model.phase else {
            Issue.record("The stopped search shouldn't show as cancelled or finished: \(model.phase)")
            return
        }
        #expect(announcements.isEmpty)
    }
}

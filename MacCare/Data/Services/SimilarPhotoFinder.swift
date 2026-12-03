import CoreGraphics
import Foundation
import ImageIO

/// Reads images and works out how they look. Implementations must run off the main actor and
/// honor task cancellation.
protocol SimilarPhotoFinding: Sendable {
    func fingerprints(
        of candidates: [SimilarPhotoCandidate],
        progress: @escaping @Sendable (SimilarPhotoProgress) -> Void
    ) async throws -> SimilarPhotoOutcome
}

/// Fingerprints images with a difference hash of a small thumbnail. It understands every format
/// macOS does, including HEIC and RAW.
///
/// The thumbnail is always made from the image itself, never from a preview embedded in the
/// file: camera previews are often letterboxed, and editors don't always update them, which would
/// make different photos look alike. ImageIO decodes JPEG and HEIC at reduced size, so they're
/// quick; RAW files are fully decoded and take longer.
struct SimilarPhotoFinder: SimilarPhotoFinding {
    /// How many images are read at once.
    var concurrency = 4

    @concurrent
    func fingerprints(
        of candidates: [SimilarPhotoCandidate],
        progress: @escaping @Sendable (SimilarPhotoProgress) -> Void
    ) async throws -> SimilarPhotoOutcome {
        var results = [ImageFingerprint?](repeating: nil, count: candidates.count)
        var done = 0
        progress(SimilarPhotoProgress(done: 0, total: candidates.count, currentName: ""))

        try await withThrowingTaskGroup(of: (Int, ImageFingerprint?).self) { group in
            var next = 0
            func addTask() {
                let index = next
                let url = URL(filePath: candidates[index].path)
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    return (index, Self.fingerprint(of: url))
                }
            }
            while next < min(concurrency, candidates.count) { addTask() }
            while let (index, fingerprint) = try await group.next() {
                results[index] = fingerprint
                done += 1
                progress(SimilarPhotoProgress(done: done, total: candidates.count, currentName: candidates[index].node.name))
                if next < candidates.count { addTask() }
            }
        }
        return SimilarPhotoOutcome(fingerprints: results)
    }

    /// The image's fingerprint, or `nil` if it can't be read as an image.
    static func fingerprint(of url: URL) -> ImageFingerprint? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        // Orientations 5–8 are rotated a quarter turn.
        if let orientation = properties?[kCGImagePropertyOrientation] as? Int, (5...8).contains(orientation) {
            swap(&width, &height)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let hash = differenceHash(of: thumbnail) else { return nil }
        return ImageFingerprint(
            hash: hash,
            pixelWidth: width > 0 ? width : thumbnail.width,
            pixelHeight: height > 0 ? height : thumbnail.height
        )
    }

    /// Shrinks the image to 9×8 grayscale and sets one bit per pixel that's darker than the pixel
    /// to its right.
    static func differenceHash(of image: CGImage) -> UInt64? {
        let width = 9, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var hash: UInt64 = 0
        for row in 0..<height {
            for column in 0..<(width - 1) {
                hash <<= 1
                if pixels[row * width + column] < pixels[row * width + column + 1] { hash |= 1 }
            }
        }
        return hash
    }
}

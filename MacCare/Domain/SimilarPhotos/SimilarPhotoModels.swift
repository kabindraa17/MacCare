import Foundation

/// An image file from a scan that the Similar Photos search will look at.
struct SimilarPhotoCandidate: Sendable {
    let path: String
    let node: FileNode
    /// The file, or a folder it's inside, is hidden.
    let isHidden: Bool
}

/// What an image looks like, reduced to a 64-bit difference hash, plus its size in pixels.
struct ImageFingerprint: Sendable, Equatable {
    /// Each bit says whether a pixel of a 9×8 grayscale thumbnail is darker than its right-hand
    /// neighbor. Photos that look alike have hashes that differ in few bits, even after resizing,
    /// recompressing or small edits.
    let hash: UInt64
    let pixelWidth: Int
    let pixelHeight: Int

    var pixelCount: Int { pixelWidth * pixelHeight }

    /// How many bits differ. 0 means the thumbnails look the same.
    func distance(to other: ImageFingerprint) -> Int {
        (hash ^ other.hash).nonzeroBitCount
    }

    /// A blank or single-color image has no edges, so its hash says nothing about what it shows.
    var isFeatureless: Bool { hash == 0 || hash == .max }
}

/// Which images the Similar Photos search compares, and how alike they must be.
struct SimilarPhotoCriteria: Sendable, Equatable, Hashable {
    /// Smaller images are usually icons and thumbnails rather than photos.
    var minimumSize: Int64 = 50_000
    var includeHidden = false
    /// Images in the Library folder belong to apps.
    var includeLibrary = false
    var similarity: Similarity = .similar

    enum Similarity: String, CaseIterable, Identifiable, Sendable {
        /// Resized or recompressed copies of the same shot.
        case nearlyIdentical
        /// Also burst shots and photos taken moments apart.
        case similar

        var id: String { rawValue }

        var title: String {
            switch self {
            case .nearlyIdentical: "Nearly Identical"
            case .similar: "Similar"
            }
        }

        /// The largest number of differing hash bits for two photos to count as alike.
        var maximumDistance: Int {
            switch self {
            case .nearlyIdentical: 4
            case .similar: 10
            }
        }
    }

    static let sizeChoices: [Int64] = [1, 50_000, 200_000, 1_000_000]

    /// Image files from the scan that pass the filters, largest first. Packages are never opened,
    /// so photos inside a Photos library are never included.
    func candidates(in index: ScanFileIndex, homeDirectory: URL) throws -> [SimilarPhotoCandidate] {
        let libraryPrefix = PathNormalizer.normalizedPath(homeDirectory) + "/Library/"
        let minimum = max(1, minimumSize)
        var candidates: [SimilarPhotoCandidate] = []
        for (position, entry) in index.entries.enumerated() {
            if position % 50_000 == 0 { try Task.checkCancellation() }
            let node = entry.node
            guard node.kind == .file, node.category == .images, node.logicalSize >= minimum else { continue }
            if !includeHidden && entry.isHidden { continue }
            let path = index.path(of: entry)
            if !includeLibrary && path.hasPrefix(libraryPrefix) { continue }
            candidates.append(SimilarPhotoCandidate(path: path, node: node, isHidden: entry.isHidden))
        }
        return candidates.sorted { $0.node.allocatedSize > $1.node.allocatedSize }
    }

    /// Indexes `result` and picks the candidates, on a background thread.
    @concurrent
    func buildCandidates(from result: ScanResult, homeDirectory: URL) async throws -> [SimilarPhotoCandidate] {
        try candidates(in: ScanFileIndex.make(from: result), homeDirectory: homeDirectory)
    }
}

struct SimilarPhotoProgress: Sendable, Equatable {
    var done: Int
    var total: Int
    var currentName: String

    var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
}

/// What the finder read: a fingerprint for each candidate it could read, in candidate order.
struct SimilarPhotoOutcome: Sendable {
    let fingerprints: [ImageFingerprint?]
    var unreadableCount: Int { fingerprints.filter { $0 == nil }.count }
}

struct SimilarPhoto: Identifiable, Sendable {
    let path: String
    let node: FileNode
    let isHidden: Bool
    let fingerprint: ImageFingerprint

    var id: String { path }
    var name: String { node.name }
    var allocatedSize: Int64 { node.allocatedSize }
    var modificationDate: Date? { node.modificationDate }
    var url: URL { URL(filePath: path, directoryHint: .notDirectory) }
    var folderPath: String { (path as NSString).deletingLastPathComponent }
    var dimensions: String { "\(fingerprint.pixelWidth) × \(fingerprint.pixelHeight)" }

    var selectedItem: SelectedItem {
        let item = SelectedItem(node: node, url: url)
        return SelectedItem(
            identity: item.identity, name: item.name, category: item.category,
            allocatedSize: item.allocatedSize, isSizeKnown: true, isHidden: isHidden
        )
    }

    /// Which photo in a group is worth keeping: the most pixels, then the largest file (less
    /// compression), then the most recently modified (likely the edited one).
    static func isBetter(_ lhs: SimilarPhoto, than rhs: SimilarPhoto) -> Bool {
        if lhs.fingerprint.pixelCount != rhs.fingerprint.pixelCount {
            return lhs.fingerprint.pixelCount > rhs.fingerprint.pixelCount
        }
        if lhs.allocatedSize != rhs.allocatedSize { return lhs.allocatedSize > rhs.allocatedSize }
        let lhsDate = lhs.modificationDate ?? .distantPast
        let rhsDate = rhs.modificationDate ?? .distantPast
        if lhsDate != rhsDate { return lhsDate > rhsDate }
        return lhs.path < rhs.path
    }
}

/// Photos that look alike. The first photo is the best one to keep.
struct SimilarPhotoGroup: Identifiable, Sendable {
    let photos: [SimilarPhoto]

    var id: String { photos[0].path }
    var best: SimilarPhoto { photos[0] }
    var others: ArraySlice<SimilarPhoto> { photos.dropFirst() }
    var totalBytes: Int64 { photos.reduce(0) { $0 + $1.allocatedSize } }
    /// Space freed by keeping only the best photo.
    var extraBytes: Int64 { others.reduce(0) { $0 + $1.allocatedSize } }

    init(photos: [SimilarPhoto]) {
        precondition(photos.count > 1, "A group needs at least two photos")
        self.photos = photos.sorted(by: SimilarPhoto.isBetter)
    }
}

struct SimilarPhotoReport: Sendable {
    let resultID: UUID
    let criteria: SimilarPhotoCriteria
    let generatedAt: Date
    /// Most space to free first.
    let groups: [SimilarPhotoGroup]
    /// Images that were compared.
    let consideredCount: Int
    /// Images MacCare couldn't read, for example because they're damaged or a format it can't open.
    let unreadableCount: Int

    var photoCount: Int { groups.reduce(0) { $0 + $1.photos.count } }
    var extraBytes: Int64 { groups.reduce(0) { $0 + $1.extraBytes } }

    init(
        resultID: UUID,
        criteria: SimilarPhotoCriteria,
        generatedAt: Date,
        candidates: [SimilarPhotoCandidate],
        outcome: SimilarPhotoOutcome
    ) throws {
        var photos: [SimilarPhoto] = []
        for (candidate, fingerprint) in zip(candidates, outcome.fingerprints) {
            guard let fingerprint, !fingerprint.isFeatureless else { continue }
            photos.append(SimilarPhoto(path: candidate.path, node: candidate.node, isHidden: candidate.isHidden, fingerprint: fingerprint))
        }
        // Best first, so each group is built around the photo it keeps.
        photos.sort(by: SimilarPhoto.isBetter)
        let clusters = try SimilarPhotoGrouping.clusters(of: photos.map(\.fingerprint), maximumDistance: criteria.similarity.maximumDistance)
        self.init(
            resultID: resultID,
            criteria: criteria,
            generatedAt: generatedAt,
            groups: clusters.map { SimilarPhotoGroup(photos: $0.map { photos[$0] }) },
            consideredCount: candidates.count,
            unreadableCount: outcome.unreadableCount
        )
    }

    private init(resultID: UUID, criteria: SimilarPhotoCriteria, generatedAt: Date, groups: [SimilarPhotoGroup], consideredCount: Int, unreadableCount: Int) {
        self.resultID = resultID
        self.criteria = criteria
        self.generatedAt = generatedAt
        self.groups = groups.sorted { $0.extraBytes == $1.extraBytes ? $0.id < $1.id : $0.extraBytes > $1.extraBytes }
        self.consideredCount = consideredCount
        self.unreadableCount = unreadableCount
    }

    /// The report without photos at or inside `paths`, for example after they or their folder
    /// moved to the Trash. Groups left with one photo are dropped.
    func removing(paths: some Sequence<String>) -> SimilarPhotoReport {
        let removed = Set(paths)
        guard !removed.isEmpty else { return self }
        let remaining = groups.compactMap { group -> SimilarPhotoGroup? in
            let photos = group.photos.filter { !PathNormalizer.isAtOrInside($0.path, anyOf: removed) }
            return photos.count > 1 ? SimilarPhotoGroup(photos: photos) : nil
        }
        return SimilarPhotoReport(
            resultID: resultID, criteria: criteria, generatedAt: generatedAt,
            groups: remaining, consideredCount: consideredCount, unreadableCount: unreadableCount
        )
    }
}

/// Groups photos around the one each group keeps. Every photo in a group is within
/// `maximumDistance` of the group's first photo, so "Check All but the Best" only ever checks
/// photos that look like the one kept. Chains aren't followed: in a slowly changing series, the
/// first and last shots can look nothing alike.
enum SimilarPhotoGrouping {
    /// Indexes into `fingerprints`, which must be ordered best first. One array per group of two
    /// or more, starting with the best photo, in ascending order. Can be stopped.
    static func clusters(of fingerprints: [ImageFingerprint], maximumDistance: Int) throws -> [[Int]] {
        let hashes = fingerprints.map(\.hash)
        var remaining = Array(fingerprints.indices)
        var clusters: [[Int]] = []
        var position = 0
        while position < remaining.count {
            try Task.checkCancellation()
            let leader = remaining[position]
            let hash = hashes[leader]
            var members = [leader]
            for other in remaining[(position + 1)...] where (hash ^ hashes[other]).nonzeroBitCount <= maximumDistance {
                members.append(other)
            }
            if members.count > 1 {
                clusters.append(members)
                let claimed = Set(members.dropFirst())
                remaining.removeAll { claimed.contains($0) }
            }
            position += 1
        }
        return clusters
    }
}

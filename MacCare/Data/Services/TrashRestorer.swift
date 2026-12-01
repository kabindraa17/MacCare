import Foundation

/// Finds trashed items and puts them back where they came from.
protocol TrashRestoring: Sendable {
    /// Where each trashed record's item is now. Must run off the main actor.
    func states(for records: [CleanupRecord]) async -> [UUID: TrashState]
    /// Moves each item from the Trash back to its original location, if that's safe.
    func restore(
        _ records: [CleanupRecord],
        allowedRoots: [URL],
        userProtected: [String]
    ) async -> [RestoreResult]
}

/// Puts items back with `FileManager.moveItem`, which never replaces anything.
///
/// Before moving, every item is checked:
/// - The record says it was moved to the Trash, and its Trash location is inside a Trash folder.
/// - The item in the Trash is the one MacCare put there (same file system identifier, or for older
///   records the same kind of item).
/// - Nothing exists at the original location, and its folder still exists.
/// - The original location passes the same safety rules as cleanup, so an item is only ever put
///   back inside folders the user granted.
actor TrashRestorer: TrashRestoring {
    private let policy: PathSafetyPolicy
    /// Names of folders that hold trashed items.
    private let trashFolderNames: Set<String>

    init(policy: PathSafetyPolicy = PathSafetyPolicy(), trashFolderNames: Set<String> = [".Trash", ".Trashes"]) {
        self.policy = policy
        self.trashFolderNames = trashFolderNames
    }

    func states(for records: [CleanupRecord]) -> [UUID: TrashState] {
        var states: [UUID: TrashState] = [:]
        states.reserveCapacity(records.count)
        for record in records {
            if Task.isCancelled { break }
            states[record.id] = state(of: record)
        }
        return states
    }

    func restore(_ records: [CleanupRecord], allowedRoots: [URL], userProtected: [String]) -> [RestoreResult] {
        records.map { record in
            RestoreResult(record: record, outcome: restore(record, allowedRoots: allowedRoots, userProtected: userProtected))
        }
    }

    // MARK: - Checks

    private enum Presence {
        case present(URLResourceValues)
        case missing
        case unknown
    }

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileIdentifierKey]

    private func presence(atPath path: String) -> Presence {
        do {
            return .present(try URL(filePath: path).resourceValues(forKeys: Self.keys))
        } catch {
            return ScanIssue.Kind.classify(error) == .vanished ? .missing : .unknown
        }
    }

    /// Whether the item in the Trash is the one MacCare moved there.
    private func isSameItem(_ values: URLResourceValues, as record: CleanupRecord) -> Bool {
        if let expected = record.fileIdentifier, let current = values.fileIdentifier {
            return expected == current
        }
        let isSymlink = values.isSymbolicLink == true
        let isContainer = !isSymlink && values.isDirectory == true
        switch record.kind {
        case .symlink: return isSymlink
        case .file: return !isSymlink && !isContainer
        case .directory, .package: return isContainer
        }
    }

    private func isInTrashFolder(_ path: String) -> Bool {
        URL(filePath: path).deletingLastPathComponent().pathComponents.contains { trashFolderNames.contains($0) }
    }

    private func state(of record: CleanupRecord) -> TrashState {
        guard record.status == .trashed else { return .notTrashed }
        if let trashPath = record.trashPath {
            switch presence(atPath: trashPath) {
            case .present(let values) where isSameItem(values, as: record):
                return .inTrash
            case .present, .missing:
                return originalExists(record) ? .backInPlace : .gone
            case .unknown:
                return originalExists(record) ? .backInPlace : .unknown
            }
        }
        return originalExists(record) ? .backInPlace : .unknown
    }

    private func originalExists(_ record: CleanupRecord) -> Bool {
        if case .present = presence(atPath: record.originalPath) { return true }
        return false
    }

    private func restore(_ record: CleanupRecord, allowedRoots: [URL], userProtected: [String]) -> RestoreResult.Outcome {
        guard record.status == .trashed else { return .failed("This item wasn't moved to the Trash.") }
        guard let trashPath = record.trashPath, isInTrashFolder(trashPath) else {
            return .failed("macOS didn't report where this item went in the Trash. Look for it in Finder and use Put Back.")
        }

        switch presence(atPath: trashPath) {
        case .present(let values):
            guard isSameItem(values, as: record) else {
                return .failed("A different item now has this name in the Trash, so MacCare left it there.")
            }
        case .missing:
            return .failed("It's no longer in the Trash. The Trash may have been emptied.")
        case .unknown:
            return .failed("MacCare can't reach the Trash. Turn on Full Disk Access for MacCare, or use Put Back in Finder.")
        }

        let original = URL(filePath: record.originalPath)
        switch presence(atPath: record.originalPath) {
        case .present:
            return .failed("Something named “\(record.name)” is already at the original location, so nothing was moved.")
        case .unknown:
            return .failed("MacCare can't check the original location. It may be outside the folders you've given it access to.")
        case .missing:
            break
        }

        let parent = original.deletingLastPathComponent()
        guard case .present(let parentValues) = presence(atPath: parent.path), parentValues.isDirectory == true else {
            return .failed("The folder it came from no longer exists. Use Put Back in Finder, or move it from the Trash yourself.")
        }

        // The original location must pass the same rules as cleanup: inside a granted folder, and
        // not a system or protected location.
        if let violation = policy.violation(forItemAt: original, allowedRoots: allowedRoots, userProtected: userProtected) {
            return .failed(violation)
        }

        do {
            try FileManager.default.moveItem(at: URL(filePath: trashPath), to: original)
            return .restored
        } catch {
            if ScanIssue.Kind.classify(error) == .permissionDenied {
                return .failed("macOS didn't allow MacCare to move it. Turn on Full Disk Access for MacCare, or use Put Back in Finder.")
            }
            return .failed(error.localizedDescription)
        }
    }
}

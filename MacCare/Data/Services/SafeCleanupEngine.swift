import Foundation
import os

/// Moves items to the macOS Trash with `FileManager.trashItem`. Never deletes permanently.
struct SystemTrash: TrashOperation {
    func moveToTrash(_ url: URL) throws -> URL? {
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        return resultingURL as URL?
    }
}

/// The outcome of re-checking an item right before it's moved.
enum IdentityCheck: Equatable, Sendable {
    case unchanged
    case missing
    case changed(String)
}

/// Compares an item on disk with the snapshot taken when it was selected.
struct FileIdentityValidator: Sendable {
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey, .totalFileSizeKey,
        .contentModificationDateKey, .fileIdentifierKey,
    ]

    func check(_ identity: FileIdentity) -> IdentityCheck {
        // A fresh URL avoids any cached resource values.
        let url = URL(filePath: identity.path)
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: Self.keys)
        } catch {
            if ScanIssue.Kind.classify(error) == .vanished { return .missing }
            return .changed("It couldn't be checked: \(error.localizedDescription)")
        }

        let isSymlink = values.isSymbolicLink == true
        let isContainer = !isSymlink && values.isDirectory == true
        switch identity.kind {
        case .symlink where !isSymlink,
             .file where isSymlink || isContainer,
             .directory where !isContainer,
             .package where !isContainer:
            return .changed("It was replaced by a different kind of item.")
        default:
            break
        }

        if let expected = identity.fileIdentifier, let current = values.fileIdentifier, expected != current {
            return .changed("It was replaced by a different item with the same name.")
        }
        if let expected = identity.logicalSize {
            let current = Int64(values.totalFileSize ?? values.fileSize ?? 0)
            if current != expected { return .changed("Its size changed after it was selected.") }
        }
        if let expected = identity.modificationDate, let current = values.contentModificationDate,
           abs(current.timeIntervalSince(expected)) > 1 {
            return .changed("It was modified after it was selected.")
        }
        return .unchanged
    }
}

/// The single path through which any module moves items to the Trash.
///
/// For each item, in order:
/// 1. Hard safety rules (`PathSafetyPolicy`): system paths, essential folders, scan-location roots,
///    folders the user protected in Settings, and anything outside the folders the user granted.
/// 2. Identity validation: the item must still be what the user selected.
/// 3. Required copies: for duplicates, another copy of the same content must still exist unchanged,
///    so the last copy of a file is never removed.
/// 4. Move to the Trash.
/// Every outcome, including skips and failures, is written to the cleanup history.
actor SafeCleanupEngine: FileCleaning {
    private let trash: any TrashOperation
    private let validator: FileIdentityValidator
    private let policy: PathSafetyPolicy
    private let history: any CleanupHistoryRepository
    private let access: any LocationAccessProviding
    private let protectedFolders: any ProtectedFoldersProviding

    init(
        trash: any TrashOperation,
        validator: FileIdentityValidator = FileIdentityValidator(),
        policy: PathSafetyPolicy,
        history: any CleanupHistoryRepository,
        access: any LocationAccessProviding,
        protectedFolders: any ProtectedFoldersProviding = NoProtectedFolders()
    ) {
        self.trash = trash
        self.validator = validator
        self.policy = policy
        self.history = history
        self.access = access
        self.protectedFolders = protectedFolders
    }

    func execute(_ plan: CleanupPlan, progress: @escaping @Sendable (CleanupProgress) -> Void) async -> CleanupReport {
        let roots = await access.activeRoots()
        let userProtected = await protectedFolders.protectedFolders()
        let total = plan.items.count
        var results: [CleanupItemResult] = []
        results.reserveCapacity(total)

        for (index, item) in plan.items.enumerated() {
            if Task.isCancelled {
                results.append(CleanupItemResult(item: item, status: .skipped("Cancelled before this item was moved.")))
                continue
            }
            progress(CleanupProgress(completed: index, total: total, currentName: item.name))
            results.append(process(item, requiredCopies: plan.advice.requiredCopies[item.path], allowedRoots: roots, userProtected: userProtected))
        }
        progress(CleanupProgress(completed: total, total: total, currentName: ""))

        let date = Date()
        let records = results.map { CleanupRecord(result: $0, source: plan.source, date: date) }
        var historyWarning: String?
        do {
            try await history.append(records)
        } catch {
            Logger.persistence.error("Writing cleanup history failed: \(error.localizedDescription, privacy: .public)")
            historyWarning = error.localizedDescription
        }
        return CleanupReport(results: results, source: plan.source, historyWarning: historyWarning)
    }

    private func process(_ item: SelectedItem, requiredCopies: [FileIdentity]?, allowedRoots: [URL], userProtected: [String]) -> CleanupItemResult {
        let url = item.url
        if let violation = policy.violation(forItemAt: url, allowedRoots: allowedRoots, userProtected: userProtected) {
            return CleanupItemResult(item: item, status: .skipped(violation))
        }
        switch validator.check(item.identity) {
        case .missing:
            return CleanupItemResult(item: item, status: .skipped("It no longer exists."))
        case .changed(let reason):
            return CleanupItemResult(item: item, status: .skipped(reason))
        case .unchanged:
            break
        }
        if let requiredCopies {
            let others = requiredCopies.filter { $0.path != item.path }
            guard !others.isEmpty else {
                return CleanupItemResult(item: item, status: .skipped("Every copy of this file was selected, so MacCare kept this one."))
            }
            guard others.contains(where: { validator.check($0) == .unchanged }) else {
                return CleanupItemResult(item: item, status: .skipped("No other copy could be confirmed. It may have been moved, changed or deleted, so MacCare kept this one."))
            }
        }
        let fileIdentifier = (try? URL(filePath: item.path).resourceValues(forKeys: [.fileIdentifierKey]))?.fileIdentifier
        do {
            let trashURL = try trash.moveToTrash(url)
            return CleanupItemResult(item: item, status: .trashed(trashURL), fileIdentifier: fileIdentifier)
        } catch {
            return CleanupItemResult(item: item, status: .failed(error.localizedDescription))
        }
    }
}

/// For tests and previews: no folders are protected.
struct NoProtectedFolders: ProtectedFoldersProviding {
    func protectedFolders() -> [String] { [] }
}

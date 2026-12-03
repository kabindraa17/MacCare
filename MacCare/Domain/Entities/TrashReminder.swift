import Foundation

/// Space from MacCare's cleanups that may still be in the Trash. Moving items to the Trash doesn't
/// free any space: macOS frees it only when the Trash is emptied, which MacCare never does itself.
///
/// Items MacCare can see in the Trash always count. Without Full Disk Access macOS hides the Trash,
/// so items MacCare can't check count only for a week after they were moved, after which the
/// reminder stops rather than asking forever about a Trash that may long since have been emptied.
/// Items that were put back, or that are no longer in the Trash, never count.
struct TrashReminder: Equatable, Sendable {
    /// How long items MacCare can't check keep counting.
    static let uncheckedWindow: TimeInterval = 7 * 86_400

    /// Items MacCare found still in the Trash.
    private(set) var confirmedCount = 0
    private(set) var confirmedBytes: Int64 = 0
    /// Items moved in the last week that MacCare couldn't check.
    private(set) var uncheckedCount = 0
    private(set) var uncheckedBytes: Int64 = 0
    /// Where the items are in the Trash, newest first, for showing them in Finder.
    private(set) var trashURLs: [URL] = []

    /// `nil` when nothing from MacCare's cleanups is waiting in the Trash.
    init?(records: [CleanupRecord], states: [UUID: TrashState], now: Date) {
        let cutoff = now.addingTimeInterval(-Self.uncheckedWindow)
        for record in records.sorted(by: { $0.date > $1.date }) {
            guard record.status == .trashed, record.restoredDate == nil else { continue }
            switch states[record.id] ?? .unknown {
            case .inTrash:
                confirmedCount += 1
                confirmedBytes += record.allocatedSize
            case .unknown where record.date >= cutoff:
                uncheckedCount += 1
                uncheckedBytes += record.allocatedSize
            default:
                continue
            }
            if let url = record.trashURL { trashURLs.append(url) }
        }
        guard confirmedCount + uncheckedCount > 0 else { return nil }
    }

    var totalBytes: Int64 { confirmedBytes + uncheckedBytes }
    var totalCount: Int { confirmedCount + uncheckedCount }
    /// MacCare saw every item counted here in the Trash.
    var isConfirmed: Bool { uncheckedCount == 0 }

    var title: String {
        isConfirmed
            ? "\(totalBytes.formattedBytes) Is Waiting in the Trash"
            : "\(totalBytes.formattedBytes) May Be Waiting in the Trash"
    }

    var message: String {
        let items = totalCount == 1 ? "An item MacCare moved is" : "Items MacCare moved are"
        let free = "Moving items to the Trash doesn't free space. To free it, empty the Trash in Finder. Until then, you can put items back."
        if isConfirmed {
            return "\(items) still in the Trash. \(free)"
        }
        return "\(items) in the Trash, unless you've emptied it since. \(free) macOS protects the Trash, so MacCare can't check it without Full Disk Access."
    }

    /// One line for the menu bar.
    var shortMessage: String {
        isConfirmed
            ? "\(totalBytes.formattedBytes) is waiting in the Trash"
            : "\(totalBytes.formattedBytes) may be waiting in the Trash"
    }
}

import Foundation
import Testing
@testable import MacCare

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let day: TimeInterval = 86_400
private let gigabyte: Int64 = 1_000_000_000

/// A record of `name` moved to the Trash `daysAgo` days ago, or skipped when `moved` is false.
private func record(_ name: String, size: Int64, daysAgo: Double = 0, moved: Bool = true) -> CleanupRecord {
    let item = SelectedItem(
        identity: FileIdentity(path: "/Users/test/\(name)", kind: .file, fileIdentifier: nil, logicalSize: nil, modificationDate: nil),
        name: name, category: .other, allocatedSize: size, isSizeKnown: true, isHidden: false
    )
    let status: CleanupItemResult.Status = moved ? .trashed(URL(filePath: "/Users/test/.Trash/\(name)")) : .skipped("Changed")
    return CleanupRecord(result: CleanupItemResult(item: item, status: status), source: .smartCare, date: now.addingTimeInterval(-daysAgo * day))
}

@Suite("Trash reminder")
struct TrashReminderTests {
    @Test func countsItemsStillInTheTrash() throws {
        let old = record("Old.zip", size: 3 * gigabyte, daysAgo: 60)
        let recent = record("Cache", size: 1 * gigabyte)
        let reminder = try #require(TrashReminder(records: [old, recent], states: [old.id: .inTrash, recent.id: .inTrash], now: now))

        #expect(reminder.confirmedBytes == 4 * gigabyte, "Items MacCare can see in the Trash count however old they are")
        #expect(reminder.isConfirmed)
        #expect(reminder.title == "\((4 * gigabyte).formattedBytes) Is Waiting in the Trash")
        #expect(reminder.trashURLs.map(\.lastPathComponent) == ["Cache", "Old.zip"], "Newest first")
    }

    @Test func nothingWaitsOnceTheTrashIsEmptiedOrItemsArePutBack() {
        let emptied = record("A", size: gigabyte)
        let putBack = record("B", size: gigabyte)
        var restored = record("C", size: gigabyte)
        restored.restoredDate = now
        let skipped = record("D", size: gigabyte, moved: false)

        let reminder = TrashReminder(
            records: [emptied, putBack, restored, skipped],
            states: [emptied.id: .gone, putBack.id: .backInPlace, restored.id: .inTrash, skipped.id: .notTrashed],
            now: now
        )
        #expect(reminder == nil)
    }

    @Test func itemsMacCareCantCheckCountForAWeek() throws {
        let recent = record("Recent", size: 2 * gigabyte, daysAgo: 6)
        let old = record("Old", size: 5 * gigabyte, daysAgo: 8)
        let reminder = try #require(TrashReminder(records: [recent, old], states: [recent.id: .unknown, old.id: .unknown], now: now))

        #expect(reminder.uncheckedBytes == 2 * gigabyte, "Unchecked items stop counting after a week")
        #expect(!reminder.isConfirmed)
        #expect(reminder.title == "\((2 * gigabyte).formattedBytes) May Be Waiting in the Trash")
        #expect(reminder.message.contains("Full Disk Access"))

        let later = TrashReminder(records: [recent], states: [recent.id: .unknown], now: now.addingTimeInterval(2 * day))
        #expect(later == nil, "The reminder ends instead of asking forever")
    }

    @Test func itemsNotCheckedYetCountAsUnknown() throws {
        let item = record("Cache", size: gigabyte)
        let reminder = try #require(TrashReminder(records: [item], states: [:], now: now))
        #expect(reminder.uncheckedCount == 1)
    }

    @Test func mixedRemindersAreNotConfirmed() throws {
        let seen = record("Seen", size: gigabyte)
        let unseen = record("Unseen", size: gigabyte)
        let reminder = try #require(TrashReminder(records: [seen, unseen], states: [seen.id: .inTrash, unseen.id: .unknown], now: now))
        #expect(reminder.totalBytes == 2 * gigabyte)
        #expect(reminder.title.contains("May Be"))
    }

    @Test func messagesExplainThatEmptyingFreesTheSpace() throws {
        let one = record("Cache", size: gigabyte)
        let reminder = try #require(TrashReminder(records: [one], states: [one.id: .inTrash], now: now))
        #expect(reminder.message.hasPrefix("An item MacCare moved is still in the Trash."))
        #expect(reminder.message.contains("empty the Trash in Finder"))
        #expect(reminder.shortMessage == "\(gigabyte.formattedBytes) is waiting in the Trash")
    }
}

// MARK: - Low storage notification

@Suite("Low storage notification and the Trash")
struct LowStorageTrashTests {
    private var health: StorageHealth {
        StorageHealth.evaluate(VolumeInfo(
            name: "Macintosh HD", formatDescription: nil, totalCapacity: 500 * gigabyte,
            availableCapacity: 4 * gigabyte, availableForImportantUsage: 4 * gigabyte
        ))
    }

    @Test func mentionsItemsConfirmedInTheTrash() throws {
        let item = record("Cache", size: 3 * gigabyte)
        let reminder = TrashReminder(records: [item], states: [item.id: .inTrash], now: now)
        let notification = AppNotification.lowStorage(health, trash: reminder)
        #expect(notification.body.contains("Emptying the Trash frees \((3 * gigabyte).formattedBytes)"))
        #expect(notification.destination == SidebarItem.dashboard.rawValue)
    }

    @Test func neverGuessesAboutTheTrash() throws {
        let item = record("Cache", size: 3 * gigabyte)
        let reminder = TrashReminder(records: [item], states: [item.id: .unknown], now: now)
        let notification = AppNotification.lowStorage(health, trash: reminder)
        #expect(notification == .lowStorage(health), "Items MacCare couldn't check aren't mentioned")
        #expect(notification.destination == SidebarItem.smartCare.rawValue)
    }
}

// MARK: - Model

/// Reports fixed states instead of looking on disk.
private actor FixedTrashStates: TrashRestoring {
    var states: [UUID: TrashState]
    init(_ states: [UUID: TrashState]) { self.states = states }
    func set(_ newStates: [UUID: TrashState]) { states = newStates }
    func states(for records: [CleanupRecord]) -> [UUID: TrashState] { states }
    func restore(_ records: [CleanupRecord], allowedRoots: [URL], userProtected: [String]) -> [RestoreResult] { [] }
}

@Suite("TrashReminderModel")
@MainActor
struct TrashReminderModelTests {
    @Test func followsTheTrash() async throws {
        let history = InMemoryHistory()
        let moved = record("Cache", size: gigabyte)
        try await history.append([moved, record("Skipped", size: gigabyte, moved: false)])
        let states = FixedTrashStates([moved.id: .inTrash])
        let actions = RecordingFileActions()
        let model = TrashReminderModel(history: history, restorer: states, actions: actions)

        await model.refresh(now: now)
        #expect(model.reminder?.confirmedBytes == gigabyte)

        model.showInFinder()
        #expect(actions.revealed == [[URL(filePath: "/Users/test/.Trash/Cache")]])

        // You empty the Trash in Finder.
        await states.set([moved.id: .gone])
        await model.refresh(now: now)
        #expect(model.reminder == nil)
    }

    @Test func showsNothingWithoutCleanups() async {
        let model = TrashReminderModel(history: InMemoryHistory(), restorer: FixedTrashStates([:]), actions: RecordingFileActions())
        await model.refresh(now: now)
        #expect(model.reminder == nil)
        model.showInFinder()
    }
}

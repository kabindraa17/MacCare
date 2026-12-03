import XCTest

/// The Trash section: Put Back for items MacCare moved, and Delete for good after confirming.
/// In UI testing mode the Trash is a folder inside the fixture.
final class TrashUITests: MacCareUITestCase {
    private var selectionBar: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
    }

    /// Moves the fixture's scratch file on the Desktop to the Trash, then opens the Trash section.
    private func trashScratchNotesAndOpenTrash() {
        open(.storageAnalyzer)
        scanFixture()
        open(rowNamed: "Desktop")
        waitFor(row(named: Fixture.scratchNotes))
        checkbox(for: Fixture.scratchNotes).click()
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        sheet.buttons["cleanup.confirm"].click()
        waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10)
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)

        open(.trash)
        waitFor(row(named: Fixture.scratchNotes), timeout: 10, "The trashed file should be listed in the Trash")
    }

    private var emptyTrash: XCUIElement { text("The Trash Is Empty") }

    /// A SwiftUI alert. On macOS it's attached to the window, so it appears as a sheet labelled
    /// “alert” rather than as an alert.
    private var alert: XCUIElement {
        app.sheets.matching(NSPredicate(format: "label == 'alert'")).firstMatch
    }

    func testPuttingBackAnItemMacCareMoved() {
        trashScratchNotesAndOpenTrash()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "value ENDSWITH '/Desktop'")).firstMatch.exists,
            "MacCare knows it came from the Desktop"
        )

        cell(named: Fixture.scratchNotes).click()
        waitFor(app.buttons["Put Back"], timeout: 5).click()
        let done = waitFor(alert, timeout: 10, "Put Back should report what it did")
        XCTAssertTrue(done.staticTexts["Put Back 1 Item"].exists)
        done.buttons["OK"].click()

        waitFor(emptyTrash, timeout: 10, "The Trash should be empty again")
    }

    func testDeletingForGoodAsksFirst() {
        trashScratchNotesAndOpenTrash()
        XCTAssertTrue(text("1 item, 4 KB").exists || app.staticTexts["trash.summary"].exists)

        cell(named: Fixture.scratchNotes).click()
        app.buttons["trash.delete"].click()

        let confirm = waitFor(alert, timeout: 5, "Deleting should ask first")
        XCTAssertTrue(confirm.staticTexts["Delete “\(Fixture.scratchNotes)” Permanently?"].exists)
        XCTAssertTrue(
            confirm.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "You can't undo this.")).firstMatch.exists,
            "The confirmation says it can't be undone"
        )

        // Cancel first: nothing happens.
        confirm.buttons["Cancel"].click()
        waitForDisappearance(of: confirm)
        XCTAssertTrue(row(named: Fixture.scratchNotes).exists, "Cancelling deletes nothing")

        // Then confirm.
        app.buttons["trash.delete"].click()
        waitFor(alert, timeout: 5).buttons["Delete Permanently"].click()
        waitFor(emptyTrash, timeout: 10, "The item should be gone for good")
    }
}

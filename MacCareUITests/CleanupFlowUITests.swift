import XCTest

/// Selecting files, reviewing, moving them to the Trash, and putting them back from the history.
/// In UI testing mode the Trash is a folder inside the fixture.
final class CleanupFlowUITests: MacCareUITestCase {
    /// Scans the fixture and opens Desktop, which holds one small file.
    private func showScratchNotesInAnalyzer() {
        open(.storageAnalyzer)
        scanFixture()
        open(rowNamed: "Desktop")
        waitFor(row(named: Fixture.scratchNotes))
    }

    private var selectionBar: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
    }

    func testMovingAFileToTheTrashAndPuttingItBack() {
        showScratchNotesInAnalyzer()

        // Check the file and review.
        checkbox(for: Fixture.scratchNotes).click()
        waitFor(selectionBar, timeout: 5, "Checking a file should show the selection bar")
        XCTAssertTrue(selectionBar.staticTexts["1 selected"].exists)
        selectionBar.buttons["Review & Move to Trash…"].click()

        // Confirm.
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5, "The review sheet should open")
        XCTAssertTrue(sheet.staticTexts["Move 1 Item to the Trash?"].exists)
        sheet.buttons["cleanup.confirm"].click()

        let resultTitle = waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10)
        XCTAssertEqual(resultTitle.value as? String, "Moved 1 Item to the Trash")
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)

        // The file leaves the scan results, and the selection is cleared.
        waitForDisappearance(of: row(named: Fixture.scratchNotes), "A trashed file should leave the scan results")
        XCTAssertFalse(selectionBar.exists)

        // The history records it and can put it back.
        open(.cleanupHistory)
        waitFor(row(named: Fixture.scratchNotes), timeout: 10, "The history should record the trashed file")
        cell(named: Fixture.scratchNotes).click()
        waitFor(app.buttons["Put Back"].firstMatch, timeout: 5, "Selecting a record should offer Put Back").click()

        let restoreSheet = waitFor(app.sheets.firstMatch, timeout: 10, "Putting back should report the result")
        XCTAssertTrue(restoreSheet.staticTexts["Put Back 1 Item"].waitForExistence(timeout: 5))
        restoreSheet.buttons["Done"].click()
        waitForDisappearance(of: restoreSheet)

        // The file is back on disk: the File Browser lists the folder live, without a scan.
        open(.fileBrowser)
        open(rowNamed: "Desktop")
        waitFor(row(named: Fixture.scratchNotes), timeout: 10, "The file should be back in Desktop")
    }

    func testCancellingTheReviewLeavesEverythingInPlace() {
        showScratchNotesInAnalyzer()

        checkbox(for: Fixture.scratchNotes).click()
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()

        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        sheet.buttons["cleanup.cancel"].click()
        waitForDisappearance(of: sheet)

        XCTAssertTrue(row(named: Fixture.scratchNotes).exists, "Cancelling must not move anything")
        XCTAssertTrue(selectionBar.staticTexts["1 selected"].exists, "Cancelling keeps the selection")

        open(.cleanupHistory)
        waitFor(text("No Cleanups Yet"), timeout: 10, "Nothing should be recorded")
    }

    func testUncheckingInTheReviewSheetSkipsThatItem() {
        open(.storageAnalyzer)
        scanFixture()
        open(rowNamed: "Documents")
        waitFor(row(named: Fixture.oldReport))

        checkbox(for: Fixture.oldReport).click()
        checkbox(for: Fixture.duplicateOriginal).click()
        waitFor(selectionBar, timeout: 5)
        XCTAssertTrue(selectionBar.staticTexts["2 selected"].exists)
        selectionBar.buttons["Review & Move to Trash…"].click()

        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        XCTAssertTrue(sheet.staticTexts["Move 2 Items to the Trash?"].exists)
        sheet.checkBoxes["Select \(Fixture.oldReport)"].click()
        waitFor(sheet.staticTexts["Move 1 Item to the Trash?"], timeout: 5, "Unchecking should update the count")

        sheet.buttons["cleanup.confirm"].click()
        XCTAssertEqual(waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10).value as? String, "Moved 1 Item to the Trash")
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)

        waitForDisappearance(of: row(named: Fixture.duplicateOriginal))
        XCTAssertTrue(row(named: Fixture.oldReport).exists, "The unchecked file must stay")
    }
}

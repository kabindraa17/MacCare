import XCTest

/// Downloads: sorts the fixture's Downloads folder into downloads that can probably go, and moves
/// an installer for an installed app to the Trash.
final class DownloadsUITests: MacCareUITestCase {
    private var selectionBar: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
    }

    /// A checkable row reads as one checkbox labelled with the row's text, which starts with the
    /// item's name.
    private func row(_ name: String) -> XCUIElement {
        app.checkBoxes.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    func testSortsDownloadsAndMovesAnInstallerToTheTrash() {
        open(.downloads)
        scanFixture()

        let installer = waitFor(row("FixtureEditor-2.1-universal.dmg"), timeout: 30, "The installer for the fixture's app should be listed")
        XCTAssertTrue(installer.label.contains("Fixture Editor 2.1 is installed."), "Got “\(installer.label)”")

        let archive = waitFor(row("Field Notes.zip"), timeout: 5, "The unpacked archive should be listed")
        XCTAssertTrue(archive.label.contains("Its contents are in “Field Notes” next to it."), "Got “\(archive.label)”")

        let copy = waitFor(row("Invoice (1).pdf"), timeout: 5, "The second download of the invoice should be listed")
        XCTAssertTrue(copy.label.contains("Same content as “Invoice.pdf”, which stays."), "Got “\(copy.label)”")
        XCTAssertFalse(row("Invoice.pdf").exists, "The copy MacCare keeps isn't offered")

        waitFor(row("Song.mp3.crdownload"), timeout: 5, "The unfinished download should be listed")
        waitFor(row("Old Brochure.pdf"), timeout: 5, "The download from over a year ago should be listed")
        XCTAssertFalse(row(Fixture.duplicateCopy).exists, "A recent download with no copy in Downloads isn't listed")

        let summary = app.staticTexts["downloads.summary"]
        XCTAssertTrue((summary.value as? String)?.hasPrefix("5 Downloads Can Probably Go") == true, "Got “\(summary.value ?? "")”")

        // Move the installer to the Trash through the usual review. Its checkbox is at the row's left.
        installer.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 8, dy: 0)).click()
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        sheet.buttons["cleanup.confirm"].click()
        XCTAssertEqual(waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10).value as? String, "Moved 1 Item to the Trash")
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)
        waitForDisappearance(of: installer, "A trashed installer should leave the list")
        XCTAssertTrue(row("Field Notes.zip").exists, "The rest stay listed")
    }
}

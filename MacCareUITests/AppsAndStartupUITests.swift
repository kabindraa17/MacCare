import XCTest

/// Applications: the unused-apps filter and the Startup list.
final class AppsAndStartupUITests: MacCareUITestCase {
    private var selectionBar: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
    }

    func testStartupListsABrokenAgentAndMovesItToTheTrash() {
        open(.applications)
        let startup = app.radioButtons["Startup"]
        waitFor(startup, timeout: 10, "Applications should offer a Startup view").click()

        // The fixture's launch agent starts a program that's gone. A checkable row reads as one
        // checkbox labelled with the row's text.
        let checkbox = app.checkBoxes.matching(NSPredicate(format: "label BEGINSWITH 'com.example.FixtureSync'")).firstMatch
        waitFor(checkbox, timeout: 15, "The fixture's launch agent should be listed")
        XCTAssertTrue(checkbox.label.contains("Program missing"), "Got “\(checkbox.label)”")
        XCTAssertTrue(app.buttons["Open Login Items Settings…"].exists)

        // Move it to the Trash through the usual review. The row reads as one element as wide as
        // the row, so click the checkbox at its left edge.
        checkbox.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 8, dy: 0)).click()
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        XCTAssertTrue(sheet.staticTexts["Background tasks stop after you log out or restart."].exists, "The review should explain when it stops")
        sheet.buttons["cleanup.confirm"].click()
        XCTAssertEqual(waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10).value as? String, "Moved 1 Item to the Trash")
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)
        waitForDisappearance(of: checkbox, "A trashed agent should leave the list")
    }

    func testUnusedFilterSummarizesUnusedApps() {
        open(.applications)
        let filter = waitFor(app.popUpButtons["applications.usageFilter"], timeout: 10, "Installed apps should offer a usage filter")
        filter.click()
        app.menuItems["Not Opened in 6 Months"].click()

        // The summary counts the unused apps out of all of them.
        let summary = waitFor(app.staticTexts["applications.unusedSummary"], timeout: 10)
        XCTAssertTrue((summary.value as? String)?.contains("not opened in 6 months") == true, "Got “\(summary.value ?? "")”")
    }
}

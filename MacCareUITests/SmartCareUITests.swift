import XCTest

/// Smart Care finds what the fixture planted, checks only Safe items, and cleans them.
final class SmartCareUITests: MacCareUITestCase {
    func testSmartCareChecksSafeItemsAndCleansThem() {
        open(.smartCare)
        scanFixture()

        // Every section the fixture feeds.
        waitFor(text("App Caches"), "The fixture's app cache is Safe junk")
        waitFor(text("App Logs"))
        waitFor(text("node_modules Folders"), "The fixture's Node project is a developer file")
        waitFor(checkbox(for: Fixture.largeVideo), timeout: 5, "The 120 MB video is listed as a large file")

        // Safe junk is checked for you. node_modules is rated Review and large files are never
        // checked automatically.
        XCTAssertEqual(checkboxValue("Select all App Caches"), 1)
        XCTAssertEqual(checkboxValue("Select all App Logs"), 1)
        XCTAssertEqual(checkboxValue("Select all node_modules Folders"), 0)
        XCTAssertEqual(checkbox(for: Fixture.largeVideo).value as? Int, 0)

        // Clean the recommended items.
        let selectionBar = app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        XCTAssertTrue(sheet.staticTexts.matching(NSPredicate(format: "value == 'Move 2 Items to the Trash?'")).firstMatch.exists)
        sheet.buttons["cleanup.confirm"].click()
        XCTAssertEqual(waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10).value as? String, "Moved 2 Items to the Trash")
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)

        // The cleaned groups leave Smart Care; the rest stays.
        waitForDisappearance(of: text("App Caches"))
        XCTAssertFalse(text("App Logs").exists)
        XCTAssertTrue(text("node_modules Folders").exists)

        // The history records where the cleanup came from.
        open(.cleanupHistory)
        waitFor(row(named: "com.example.FixtureApp"), timeout: 10)
    }

    func testCheckRecommendedRechecksSafeItems() {
        open(.smartCare)
        scanFixture()
        waitFor(text("App Caches"))

        checkbox(forLabel: "Select all App Caches").click()
        XCTAssertEqual(checkboxValue("Select all App Caches"), 0)

        app.buttons["Check Recommended"].firstMatch.click()
        XCTAssertEqual(checkboxValue("Select all App Caches"), 1)
    }

    func testDuplicatesCardOpensDuplicateFinder() {
        open(.smartCare)
        scanFixture()
        waitFor(app.buttons["Find Duplicates…"].firstMatch).click()
        waitFor(app.buttons["Find Duplicates"].firstMatch, timeout: 5, "Should open the Duplicate Finder, ready to search")
    }

    private func checkbox(forLabel label: String) -> XCUIElement {
        app.checkBoxes[label].firstMatch
    }

    private func checkboxValue(_ label: String) -> Int? {
        let box = checkbox(forLabel: label)
        XCTAssertTrue(box.waitForExistence(timeout: 5), "No checkbox “\(label)”")
        return box.value as? Int
    }
}

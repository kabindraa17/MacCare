import XCTest

/// Scanning a folder again shows which folders grew or shrank since the previous scan, and the
/// comparison follows cleanups made afterwards.
final class ScanComparisonUITests: MacCareUITestCase {
    private var selectionBar: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
    }

    private var headline: XCUIElement {
        app.staticTexts["scanChanges.headline"]
    }

    func testComparisonFollowsACleanupAndOpensTheFolder() {
        // First scan: there's nothing to compare with yet.
        open(.largeOldFiles)
        scanFixture()
        waitFor(row(named: Fixture.largeVideo), "The 120 MB video is a large file")
        open(.dashboard)
        waitFor(text("Changes Since Last Scan"), timeout: 5)
        XCTAssertFalse(headline.exists, "One scan has nothing to compare with")

        // Second scan: nothing changed in between.
        waitFor(app.buttons["dashboard.scanAgain"], timeout: 5).click()
        open(.dashboard)
        let shown = waitFor(headline, "The second scan should be compared with the first")
        XCTAssertTrue((shown.value as? String)?.contains("is about the same size") == true, "Got “\(shown.value ?? "")”")

        // Move the video in Movies to the Trash.
        open(.largeOldFiles)
        waitFor(row(named: Fixture.largeVideo), timeout: 10)
        checkbox(for: Fixture.largeVideo).click()
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        sheet.buttons["cleanup.confirm"].click()
        waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10)
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)

        // The comparison follows the cleanup without another scan.
        open(.dashboard)
        let shrank = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@", "“\(Fixture.home)” shrank"), object: headline)
        XCTAssertEqual(XCTWaiter.wait(for: [shrank], timeout: 5), .completed, "Got “\(headline.value ?? "")”")
        let movies = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'scanChanges.row' AND label BEGINSWITH 'Movies shrank'"))
            .firstMatch
        XCTAssertTrue(movies.waitForExistence(timeout: 5), "Movies lost the 120 MB video")

        // Clicking the change opens Movies in the Storage Analyzer.
        movies.click()
        let titled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title == 'Storage Analyzer'"), object: app.windows.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [titled], timeout: 5), .completed, "Clicking a change should open the Storage Analyzer")
        waitFor(app.buttons["Movies"], timeout: 5, "The analyzer should be inside Movies")
        XCTAssertTrue(app.buttons["Enclosing folder"].isEnabled, "Movies is below the scanned folder")
    }
}

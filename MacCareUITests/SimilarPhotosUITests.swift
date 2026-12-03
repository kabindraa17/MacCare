import XCTest

/// Similar Photos groups the fixture's two versions of the same picture and cleans the extra one.
final class SimilarPhotosUITests: MacCareUITestCase {
    func testFindsSimilarPhotosAndKeepsTheBest() {
        open(.similarPhotos)
        scanFixture()

        waitFor(app.buttons["Find Similar Photos"].firstMatch).click()

        let original = waitFor(checkbox(for: Fixture.similarPhoto), "The larger version should be listed")
        let smaller = waitFor(checkbox(for: Fixture.similarPhotoSmall), timeout: 5, "The smaller version should be listed")
        XCTAssertFalse(checkbox(for: Fixture.differentPhoto).exists, "A different picture isn't similar")
        XCTAssertEqual(original.value as? Int, 0, "Nothing is checked automatically")
        XCTAssertEqual(smaller.value as? Int, 0)

        app.buttons["Check All but the Best"].firstMatch.click()
        XCTAssertEqual(smaller.value as? Int, 1)
        XCTAssertEqual(original.value as? Int, 0, "The highest resolution version is kept")

        let selectionBar = app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        XCTAssertTrue(
            sheet.staticTexts.matching(NSPredicate(format: "label CONTAINS 'aren’t identical' OR value CONTAINS 'aren’t identical' OR label CONTAINS \"aren't identical\" OR value CONTAINS \"aren't identical\"")).firstMatch.exists,
            "The review should warn that similar photos aren't identical"
        )
        sheet.buttons["cleanup.confirm"].click()
        XCTAssertEqual(waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10).value as? String, "Moved 1 Item to the Trash")
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)

        // With one photo left the group is gone.
        waitFor(text("No Similar Photos"), timeout: 10)
    }
}

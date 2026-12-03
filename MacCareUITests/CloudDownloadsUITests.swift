import XCTest

/// iCloud Downloads: lists the fixture's files in its stand-in for iCloud Drive, warns about the
/// one that isn't uploaded, and removes the download of the one that is.
final class CloudDownloadsUITests: MacCareUITestCase {
    func testRemovesTheDownloadOfAFileSafelyInICloud() {
        open(.cloudDownloads)
        scanFixture()

        let summary = waitFor(app.staticTexts["cloud.summary"], timeout: workTimeout, "The summary should appear after the scan")
        XCTAssertEqual(summary.value as? String, "1 file is safely in iCloud, using 12 MB")
        let warning = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "so this Mac has the only copy")).firstMatch
        XCTAssertTrue(warning.exists, "Files that aren't uploaded should be called out")
        XCTAssertTrue((warning.value as? String)?.contains("Your iCloud storage is full") == true, "Got “\(warning.value ?? "")”")

        waitFor(row(named: Fixture.cloudFile), timeout: 5)
        XCTAssertFalse(row(named: Fixture.notUploadedFile).exists, "Files not in iCloud are on their own filter")

        // Check the file and review.
        checkbox(for: Fixture.cloudFile).click()
        waitFor(app.buttons["cloud.removeDownloads"], timeout: 5).click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5, "The review sheet should open")
        XCTAssertEqual(sheet.staticTexts["cloud.reviewTitle"].value as? String, "Remove the Downloads of 1 File?")
        sheet.buttons["cloud.confirmRemoval"].click()
        XCTAssertEqual(waitFor(sheet.staticTexts["cloud.resultTitle"], timeout: 10).value as? String, "Removed 1 Download")
        sheet.buttons["cloud.done"].click()
        waitForDisappearance(of: sheet)

        waitForDisappearance(of: row(named: Fixture.cloudFile), "A removed download should leave the list")
        XCTAssertEqual(app.staticTexts["cloud.summary"].value as? String, "No downloads to remove")

        // The file that isn't uploaded is still listed, under its own filter.
        app.radioButtons["Not in iCloud Yet"].click()
        waitFor(row(named: Fixture.notUploadedFile), timeout: 5, "The file that isn't uploaded should be listed")
    }
}

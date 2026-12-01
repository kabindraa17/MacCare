import XCTest

/// Each module that works from a scan finds what the fixture planted for it.
final class ScanFeaturesUITests: MacCareUITestCase {
    func testStorageAnalyzerScansAndDrillsIntoAFolder() {
        open(.storageAnalyzer)
        scanFixture()

        open(rowNamed: "Movies")
        waitFor(row(named: Fixture.largeVideo), "Opening Movies should list its file")
    }

    func testLargeAndOldFilesListsOnlyTheLargeFileByDefault() {
        open(.largeOldFiles)
        scanFixture()

        waitFor(row(named: Fixture.largeVideo), "The 120 MB file is over the 100 MB default")
        XCTAssertFalse(row(named: Fixture.scratchNotes).exists, "A 4 KB file shouldn't match the default filter")
        XCTAssertFalse(row(named: Fixture.duplicateOriginal).exists, "A 2 MB file shouldn't match the default filter")
    }

    func testDuplicateFinderFindsIdenticalFilesInDifferentFolders() {
        open(.duplicates)
        scanFixture()

        let find = waitFor(app.buttons["Find Duplicates"].firstMatch)
        find.click()

        waitFor(row(named: Fixture.duplicateOriginal), "Both copies should be listed")
        waitFor(row(named: Fixture.duplicateCopy), "Both copies should be listed")
        XCTAssertFalse(row(named: Fixture.oldReport).exists, "A file with no copy isn't a duplicate")
    }

    func testSmartJunkCleanerFindsCachesAndLogs() {
        open(.smartJunk)
        scanFixture()

        waitFor(text("App Caches"), "The fixture has an app cache in Library/Caches")
        waitFor(text("App Logs"), "The fixture has an app log in Library/Logs")
    }

    func testDeveloperCleanupFindsNodeModules() {
        open(.developerCleanup)
        scanFixture()

        waitFor(text("node_modules Folders"), "The fixture has a Node project with node_modules")
    }

    func testScanResultsAreSharedAcrossModules() {
        open(.storageAnalyzer)
        scanFixture()
        waitFor(row(named: "Movies"))

        // One scan feeds every module, so none of them should ask to scan again.
        open(.largeOldFiles)
        waitFor(row(named: Fixture.largeVideo), timeout: 10)
        XCTAssertFalse(scanFixtureButton.exists)

        open(.smartJunk)
        waitFor(text("App Caches"), timeout: 10)
        XCTAssertFalse(scanFixtureButton.exists)
    }
}

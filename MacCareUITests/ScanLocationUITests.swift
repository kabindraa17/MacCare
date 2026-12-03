import XCTest

/// Giving MacCare access to a folder, from a first launch with no folders.
final class ScanLocationUITests: MacCareUITestCase {
    override var preseedsLocation: Bool { false }

    func testChoosingAFolderInStorageAnalyzerThenScanningShowsItsContents() {
        open(.storageAnalyzer)
        waitFor(text("Choose a Folder to Scan"), timeout: 5, "A first launch should ask for a folder")

        app.buttons["Choose Folder…"].firstMatch.click()
        scanFixture()

        for folder in Fixture.topLevelFolders {
            waitFor(row(named: folder), "Scan results should list “\(folder)”")
        }
    }

    func testAddingAndRemovingAFolderInSettings() {
        open(.settings)
        waitFor(text("No folders yet."), timeout: 5)

        app.buttons["Add Folder…"].firstMatch.click()
        waitFor(text(Fixture.home), timeout: 5, "The added folder should be listed")
        XCTAssertFalse(text("No folders yet.").exists)

        app.buttons["Remove \(Fixture.home)"].firstMatch.click()
        waitFor(text("No folders yet."), timeout: 5, "Removing the folder should empty the list")
        XCTAssertFalse(text(Fixture.home).exists)
    }

    func testModulesThatNeedAScanAskForAFolderFirst() {
        for item in [Sidebar.largeOldFiles, .duplicates, .smartJunk, .developerCleanup] {
            open(item)
            waitFor(text("Choose a Folder to Scan"), timeout: 5, "\(item.title) should ask for a folder")
        }
    }
}

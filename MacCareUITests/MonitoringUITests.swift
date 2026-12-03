import XCTest

/// Settings for the menu bar, notifications and automatic scans.
final class MonitoringUITests: MacCareUITestCase {
    func testSettingsOfferMenuBarAndNotifications() {
        open(.settings)
        XCTAssertTrue(app.switches["settings.showInMenuBar"].waitForExistence(timeout: 5), "The menu bar setting is missing")
        XCTAssertTrue(app.popUpButtons["settings.lowStorageAlert"].exists, "The low storage setting is missing")
        XCTAssertTrue(app.switches["settings.openAtLogin"].exists, "The login setting is missing")
    }

    func testTurningOnAutomaticScansChoosesTheFolder() {
        open(.settings)
        let frequency = app.popUpButtons["settings.automaticScanFrequency"]
        XCTAssertTrue(frequency.waitForExistence(timeout: 5), "The automatic scan setting is missing")

        frequency.click()
        app.menuItems["Every Day"].click()

        // The preseeded fixture folder is the only scan location, so it's chosen for you.
        let folder = app.popUpButtons["settings.automaticScanLocation"]
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "Choosing a frequency should show the folder")
        XCTAssertEqual(folder.value as? String, Fixture.home)
        XCTAssertTrue(app.switches["settings.notifyAfterAutomaticScan"].exists)
    }

    func testRemovingTheScannedFolderAsksForAnother() {
        open(.settings)
        let frequency = waitFor(app.popUpButtons["settings.automaticScanFrequency"], timeout: 5)
        frequency.click()
        app.menuItems["Every Day"].click()
        let folder = waitFor(app.popUpButtons["settings.automaticScanLocation"], timeout: 5)
        XCTAssertEqual(folder.value as? String, Fixture.home)

        app.buttons["Remove \(Fixture.home)"].click()

        let chooses = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Choose a Folder'"), object: folder)
        XCTAssertEqual(XCTWaiter.wait(for: [chooses], timeout: 5), .completed, "Got “\(folder.value ?? "")” instead of Choose a Folder")
    }

    // MARK: - Menu bar

    func testMenuBarShowsTheStartupDisk() {
        openMenuBar()
        waitFor(
            // The disk section reads as one element, such as "Macintosh HD, 120 GB available, …".
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS ' available'")).firstMatch,
            timeout: 5, "The menu bar should show the startup disk's free space"
        )
        XCTAssertTrue(text("No scans yet. Open MacCare to choose a folder to scan.").exists)
        XCTAssertTrue(menuBarButton("quit").exists)
    }

    func testMenuBarOpensSmartCare() {
        openMenuBar()
        menuBarButton("smartCare").click()

        waitFor(app.windows[Sidebar.smartCare.title], timeout: 5, "Smart Care should open in the main window")
        waitForDisappearance(of: menuBarButton("open"), timeout: 5, "The menu bar window should close")
    }

    func testMenuBarBringsBackAClosedWindow() {
        let window = waitFor(app.windows[Sidebar.dashboard.title], timeout: 5)
        window.typeKey("w", modifierFlags: .command)
        waitForDisappearance(of: window, timeout: 5, "⌘W should close the main window")

        openMenuBar()
        menuBarButton("settings").click()

        waitFor(app.windows[Sidebar.settings.title], timeout: 5, "Settings should open in a new main window")
        XCTAssertEqual(mainWindows.count, 1, "The menu bar should never open a second main window")
    }

    func testMenuBarShowsAHiddenAppsWindow() {
        waitFor(app.windows[Sidebar.dashboard.title], timeout: 5)
        app.typeKey("h", modifierFlags: .command)
        waitForDisappearance(of: app.windows[Sidebar.dashboard.title], timeout: 5, "⌘H should hide MacCare")

        openMenuBar()
        menuBarButton("open").click()

        waitFor(app.windows[Sidebar.dashboard.title], timeout: 5, "Open MacCare should bring the hidden window back")
        // Give a second window time to appear, if one were opened.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(mainWindows.count, 1, "Unhiding should never add a second main window")
    }

    func testMenuBarShowsTheLatestScan() {
        open(.smartCare)
        scanFixture()

        // Scan Again replaces the scan's progress only once the scan has finished and its summary
        // is saved, so waiting for it waits for the scan itself, not for Smart Care to draw.
        openMenuBar()
        let scanAgain = waitFor(menuBarButton("scanAgain"), "The scan should finish")
        XCTAssertTrue(scanAgain.isEnabled)
        XCTAssertTrue(text(Fixture.home).exists, "The menu bar should name the scanned folder")
        XCTAssertFalse(text("No scans yet. Open MacCare to choose a folder to scan.").exists)
    }

    // MARK: - Trash reminder

    func testCleanupRemindsYouToEmptyTheTrash() {
        open(.dashboard)
        XCTAssertFalse(app.staticTexts["trashReminder.title"].exists, "Nothing is in the Trash yet")

        // Clean what Smart Care recommends: the fixture's app cache and logs.
        open(.smartCare)
        scanFixture()
        waitFor(text("App Caches"), "The scan should finish")
        let selectionBar = app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        sheet.buttons["cleanup.confirm"].click()
        waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10)
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)

        // The Dashboard says the space isn't free until the Trash is emptied.
        open(.dashboard)
        let title = waitFor(app.staticTexts["trashReminder.title"], timeout: 10, "The Dashboard should mention the Trash")
        XCTAssertTrue((title.value as? String)?.hasSuffix("Is Waiting in the Trash") == true, "Got “\(title.value ?? "")”")
        XCTAssertTrue(app.buttons["trashReminder.show"].exists)

        // So does the menu bar.
        openMenuBar()
        let line = waitFor(menuBarButton("trashReminder"), timeout: 5, "The menu bar should mention the Trash")
        XCTAssertTrue((line.value as? String)?.hasSuffix("is waiting in the Trash") == true, "Got “\(line.value ?? "")”")
        XCTAssertTrue(menuBarButton("showTrash").exists)
    }

    // MARK: - Helpers

    /// Closes the menu bar window before quitting, so the next launch starts in front.
    override func tearDown() async throws {
        if let app, menuBarButton("open").exists {
            app.typeKey(.escape, modifierFlags: [])
        }
        try await super.tearDown()
    }

    /// Windows other than the menu bar's.
    private var mainWindows: XCUIElementQuery {
        app.windows.matching(NSPredicate(format: "title IN %@", Sidebar.allCases.map(\.title)))
    }

    private func menuBarButton(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "menuBar.\(name)").firstMatch
    }

    /// Clicks MacCare's menu bar icon and waits for its window.
    private func openMenuBar(file: StaticString = #filePath, line: UInt = #line) {
        let icon = waitFor(app.statusItems.firstMatch, timeout: 10, "MacCare's menu bar icon is missing", file: file, line: line)
        icon.click()
        waitFor(menuBarButton("open"), timeout: 5, "The menu bar window didn't open", file: file, line: line)
    }
}

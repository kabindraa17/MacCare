import XCTest

/// The welcome guide that opens the first time MacCare runs.
final class WelcomeUITests: MacCareUITestCase {
    override var preseedsLocation: Bool { false }
    override var showsWelcome: Bool { true }

    private var guide: XCUIElement { app.sheets.firstMatch }

    private func title(_ string: String) -> XCUIElement {
        // Not `firstMatch`: its quick lookup misses this header text in the sheet, though a full
        // query (`count`, `element(boundBy:)`) finds it.
        guide.staticTexts
            .matching(NSPredicate(format: "identifier == 'welcome.title' AND label == %@", string))
            .element(boundBy: 0)
    }

    /// A control in the guide by identifier. Skip is styled as a link, so it isn't a button.
    private func control(_ identifier: String) -> XCUIElement {
        guide.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func continueToNextPage() {
        guide.buttons["welcome.continue"].click()
    }

    func testGuideWalksThroughAccessAndStartsAScan() {
        waitFor(guide, timeout: 10, "The guide opens at first launch")
        waitFor(title("Welcome to MacCare"), timeout: 5)

        continueToNextPage()
        waitFor(title("Everything Stays on Your Mac"), timeout: 5)
        guide.buttons["welcome.back"].click()
        waitFor(title("Welcome to MacCare"), timeout: 5, "Back returns to the previous page")
        continueToNextPage()
        continueToNextPage()

        waitFor(title("Choose What MacCare Can Read"), timeout: 5)
        guide.buttons["welcome.chooseHome"].click()
        waitFor(guide.descendants(matching: .any).matching(identifier: "welcome.grantedFolder").element(boundBy: 0), timeout: 5,
                "The guide shows the folder MacCare can now read")

        continueToNextPage()
        waitFor(title("Full Disk Access Is Optional"), timeout: 5)
        continueToNextPage()

        waitFor(title("You're All Set"), timeout: 5)
        guide.buttons["welcome.scan"].click()
        waitForDisappearance(of: guide, "Scanning closes the guide")
        waitFor(sidebarRow(.storageAnalyzer), timeout: 5)
        waitFor(row(named: "Desktop"), "The scan of the chosen folder runs and shows its results")
    }

    func testSkippingClosesTheGuideAndSettingsReopensIt() {
        waitFor(guide, timeout: 10)
        control("welcome.skip").click()
        waitForDisappearance(of: guide)

        open(.settings)
        let showGuide = app.buttons["settings.showWelcome"].firstMatch
        waitFor(showGuide, timeout: 5)
        showGuide.click()
        waitFor(title("Welcome to MacCare"), timeout: 5, "The guide opens again from Settings")
    }
}

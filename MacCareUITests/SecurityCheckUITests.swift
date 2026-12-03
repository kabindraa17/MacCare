import XCTest

/// Security Check: flags the fixture's suspicious launch agents and moves one to the Trash.
final class SecurityCheckUITests: MacCareUITestCase {
    private var selectionBar: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "selectionBar").firstMatch
    }

    /// A checkable row reads as one checkbox labelled with the row's text, which starts with the
    /// item's label.
    private func agentRow(_ label: String) -> XCUIElement {
        app.checkBoxes.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    func testFlagsSuspiciousAgentsAndMovesOneToTheTrash() {
        open(.securityCheck)

        // Checking reads every app's signature on this Mac, so allow time.
        let hidden = waitFor(agentRow(Fixture.hiddenHelperAgent), timeout: 90, "The unsigned hidden helper should be listed")
        XCTAssertTrue(hidden.label.contains("Not signed by a developer, and no app claims it"), "Got “\(hidden.label)”")
        XCTAssertTrue(hidden.label.contains("Runs from a hidden folder"), "Got “\(hidden.label)”")

        let appleNamed = waitFor(agentRow(Fixture.appleNamedAgent), timeout: 5, "The Apple-named script should be listed")
        XCTAssertTrue(appleNamed.label.contains("Uses an Apple-style name but isn't from Apple"), "Got “\(appleNamed.label)”")
        XCTAssertTrue(appleNamed.label.contains("Runs a script from your own folders"), "Got “\(appleNamed.label)”")

        XCTAssertTrue(app.descendants(matching: .any)["security.section.\(2)"].exists, "Needs Attention should have a section")
        XCTAssertTrue(app.descendants(matching: .any)["security.protection.xprotect"].exists, "Protections should be shown")
        let summary = app.staticTexts["security.summary"]
        XCTAssertTrue((summary.value as? String)?.contains("need attention") == true, "Got “\(summary.value ?? "")”")

        // Move the helper to the Trash through the usual review. Click the checkbox at the row's left edge.
        hidden.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 8, dy: 10)).click()
        waitFor(selectionBar, timeout: 5).buttons["Review & Move to Trash…"].click()
        let sheet = waitFor(app.sheets.firstMatch, timeout: 5)
        XCTAssertTrue(sheet.staticTexts["Background tasks stop after you log out or restart."].exists, "The review should explain when it stops")
        sheet.buttons["cleanup.confirm"].click()
        XCTAssertEqual(waitFor(sheet.staticTexts["cleanup.resultTitle"], timeout: 10).value as? String, "Moved 1 Item to the Trash")
        sheet.buttons["cleanup.done"].click()
        waitForDisappearance(of: sheet)
        waitForDisappearance(of: hidden, "A trashed agent should leave the list")
    }
}

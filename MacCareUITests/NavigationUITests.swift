import XCTest

/// Every module is reachable from the sidebar and opens its own screen.
final class NavigationUITests: MacCareUITestCase {
    func testSidebarListsEveryModule() {
        for item in Sidebar.allCases {
            XCTAssertTrue(sidebarRow(item).waitForExistence(timeout: 5), "\(item.title) is missing from the sidebar")
        }
    }

    func testEachModuleOpensFromTheSidebar() {
        for item in Sidebar.allCases {
            open(item)
            let window = app.windows.firstMatch
            let titled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title == %@", item.title), object: window)
            XCTAssertEqual(
                XCTWaiter.wait(for: [titled], timeout: 5), .completed,
                "Selecting \(item.title) showed “\(window.title)”"
            )
        }
    }

    func testSettingsShortcutOpensSettings() {
        open(.dashboard)
        app.typeKey(",", modifierFlags: .command)
        let titled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title == %@", "Settings"), object: app.windows.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [titled], timeout: 5), .completed, "⌘, didn't open Settings")
    }
}

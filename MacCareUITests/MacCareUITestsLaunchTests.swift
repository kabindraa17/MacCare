import XCTest

/// Keeps a screenshot of the Dashboard and of a completed scan, for reviewing layout changes.
final class MacCareUITestsLaunchTests: MacCareUITestCase {
    /// Off: running once per appearance makes XCUITest query every running app's state, and a
    /// stuck third-party helper process can then fail the test after a two-minute timeout.
    override class var runsForEachTargetApplicationUIConfiguration: Bool {
        false
    }

    func testLaunch() {
        open(.dashboard)
        attachScreenshot(named: "Dashboard")

        open(.storageAnalyzer)
        scanFixture()
        waitFor(row(named: "Movies"))
        attachScreenshot(named: "Storage Analyzer")
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

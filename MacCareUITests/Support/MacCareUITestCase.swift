import XCTest

/// Names from the fixture MacCare builds in UI testing mode. Keep these in sync with
/// `UITestFixture` in `MacCare/App/UITesting/UITestEnvironment.swift`.
enum Fixture {
    static let home = "UITestHome"
    static let largeVideo = "Holiday Video.mov"
    static let oldReport = "Old Report.pdf"
    static let duplicateOriginal = "Contract.pdf"
    static let duplicateCopy = "Contract copy.pdf"
    static let scratchNotes = "Scratch Notes.txt"
    static let topLevelFolders = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Pictures", "Projects"]
    static let similarPhoto = "Beach.png"
    static let similarPhotoSmall = "Beach small.png"
    static let differentPhoto = "Mountain.png"
    /// Launch agents Security Check flags.
    static let hiddenHelperAgent = "com.example.HiddenHelper"
    static let appleNamedAgent = "com.apple.fixture.updater"
    /// iCloud Downloads: a file safely in iCloud, and one that isn't uploaded.
    static let cloudFile = "Keynote Export.mov"
    static let notUploadedFile = "Field Recording.wav"
}

/// Sidebar items, by the accessibility identifier suffix set in `RootView`.
enum Sidebar: String, CaseIterable {
    case dashboard
    case smartCare
    case storageAnalyzer
    case smartJunk
    case duplicates
    case similarPhotos
    case largeOldFiles
    case downloads
    case cloudDownloads
    case developerCleanup
    case fileBrowser
    case applications
    case cleanupHistory
    case trash
    case diagnostics
    case securityCheck
    case settings

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .smartCare: "Smart Care"
        case .storageAnalyzer: "Storage Analyzer"
        case .smartJunk: "Smart Junk Cleaner"
        case .duplicates: "Duplicate Finder"
        case .similarPhotos: "Similar Photos"
        case .largeOldFiles: "Large & Old Files"
        case .downloads: "Downloads"
        case .cloudDownloads: "iCloud Downloads"
        case .developerCleanup: "Developer Cleanup"
        case .fileBrowser: "File Browser"
        case .applications: "Applications"
        case .cleanupHistory: "Cleanup History"
        case .trash: "Trash"
        case .diagnostics: "System Diagnostics"
        case .securityCheck: "Security Check"
        case .settings: "Settings"
        }
    }
}

/// Launches MacCare in UI testing mode, against a fresh fixture Home folder, and offers helpers
/// for the steps most tests share.
///
/// In UI testing mode the folder picker returns the fixture at once and "Move to Trash" uses a
/// fixture Trash, so these tests never touch real files.
@MainActor
class MacCareUITestCase: XCTestCase {
    var app: XCUIApplication!

    /// Whether the fixture Home folder is already a scan location at launch. Tests of the Add
    /// Folder flow override this to start with no folders.
    var preseedsLocation: Bool { true }

    /// Whether the welcome guide opens at launch, as it does the first time. Off for most tests.
    var showsWelcome: Bool { false }

    /// How long to wait for scans and searches. The fixture is small, so this is generous.
    let workTimeout: TimeInterval = 30

    override func setUp() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["MACCARE_UI_TESTING"] = "1"
        if preseedsLocation {
            app.launchEnvironment["MACCARE_UI_TESTING_PRESEED_LOCATION"] = "1"
        }
        if showsWelcome {
            app.launchEnvironment["MACCARE_UI_TESTING_WELCOME"] = "1"
        }
        // Start with a single fresh window rather than restoring the last run's windows.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "MacCare's window didn't appear")
        self.app = app
    }

    override func tearDown() async throws {
        app?.terminate()
        app = nil
    }

    // MARK: - Navigation

    func sidebarRow(_ item: Sidebar) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "sidebar.\(item.rawValue)").firstMatch
    }

    func open(_ item: Sidebar, file: StaticString = #filePath, line: UInt = #line) {
        let row = sidebarRow(item)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Sidebar row \(item.title) not found", file: file, line: line)
        row.click()
    }

    // MARK: - Scanning

    /// The button a module shows before the first scan, such as “Scan “UITestHome””.
    var scanFixtureButton: XCUIElement {
        app.buttons["Scan “\(Fixture.home)”"]
    }

    /// Starts a scan from the module's "ready to scan" state.
    func scanFixture(file: StaticString = #filePath, line: UInt = #line) {
        let button = scanFixtureButton
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No Scan button for the fixture folder", file: file, line: line)
        button.click()
    }

    // MARK: - Queries

    /// Text on screen. SwiftUI puts a `Text`'s string in the element's value, and an explicit
    /// accessibility label in its label, so both are checked.
    func text(_ string: String) -> XCUIElement {
        app.staticTexts.matching(Self.shows(string)).firstMatch
    }

    func checkbox(for name: String) -> XCUIElement {
        app.checkBoxes["Select \(name)"].firstMatch
    }

    /// The table or list row showing `name`. SwiftUI tables appear as outlines on macOS. Rows made
    /// with `checkableRow` combine their cells into one element whose label starts with the name.
    func row(named name: String) -> XCUIElement {
        let isRow = NSPredicate(
            format: "elementType == %d OR elementType == %d",
            XCUIElement.ElementType.outlineRow.rawValue,
            XCUIElement.ElementType.tableRow.rawValue
        )
        let showsName = NSCompoundPredicate(orPredicateWithSubpredicates: [
            Self.shows(name),
            NSPredicate(format: "label BEGINSWITH %@", name + ", "),
        ])
        return app.descendants(matching: .any).matching(isRow).containing(showsName).firstMatch
    }

    /// The name text inside the row showing `name`. Rows themselves report as not hittable, so
    /// clicks go to the text.
    func cell(named name: String) -> XCUIElement {
        row(named: name).staticTexts.matching(Self.shows(name)).firstMatch
    }

    /// Double-clicks a row, for example to open a folder.
    func open(rowNamed name: String, file: StaticString = #filePath, line: UInt = #line) {
        waitFor(row(named: name), "No row named “\(name)”", file: file, line: line)
        cell(named: name).doubleClick()
    }

    /// Matches an element whose label or value is exactly `string`.
    static func shows(_ string: String) -> NSPredicate {
        NSPredicate(format: "label == %@ OR value == %@", string, string)
    }

    @discardableResult
    func waitFor(
        _ element: XCUIElement,
        timeout: TimeInterval? = nil,
        _ message: @autoclosure () -> String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let found = element.waitForExistence(timeout: timeout ?? workTimeout)
        let detail = message()
        XCTAssertTrue(found, detail.isEmpty ? "Timed out waiting for \(element)" : detail, file: file, line: line)
        return element
    }

    func waitForDisappearance(
        of element: XCUIElement,
        timeout: TimeInterval = 10,
        _ message: @autoclosure () -> String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        let result = XCTWaiter.wait(for: [gone], timeout: timeout)
        let detail = message()
        XCTAssertEqual(result, .completed, detail.isEmpty ? "\(element) is still shown" : detail, file: file, line: line)
    }
}

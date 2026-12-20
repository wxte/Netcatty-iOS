import XCTest

final class NavigationTests: XCTestCase {
    @MainActor
    func testSwitchingTabsDoesNotMoveNavigationOrTitles() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let home = app.buttons["nav.hosts"]
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        let baseline = home.frame
        let header = app.staticTexts["page.title"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        let top = header.frame.midY
        for page in ["terminal", "files", "snippets", "settings", "hosts", "files", "hosts"] {
            let button = app.buttons["nav." + page]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            XCTAssertTrue(button.isSelected, page)
            XCTAssertEqual(home.frame.midY, baseline.midY, accuracy: 1, page)
            XCTAssertEqual(home.frame.height, baseline.height, accuracy: 1, page)
            if ["hosts", "terminal", "files", "snippets", "settings"].contains(page) {
                XCTAssertTrue(header.waitForExistence(timeout: 4), page)
                XCTAssertEqual(header.frame.midY, top, accuracy: 2, page)
            }
        }
        app.buttons["addHost"].tap()
        let telnet = app.segmentedControls.buttons["Telnet"]
        XCTAssertTrue(telnet.waitForExistence(timeout: 6))
        telnet.tap()
        XCTAssertTrue(telnet.isSelected)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '明文传输'")).firstMatch.waitForExistence(timeout: 3))
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        XCTAssertEqual(home.frame.midY, baseline.midY, accuracy: 1)
    }
}

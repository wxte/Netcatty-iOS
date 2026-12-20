import XCTest

final class NavigationTests: XCTestCase {
    @MainActor
    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor
    func testSwitchingTabsDoesNotMoveNavigationOrTitles() {
        let app = XCUIApplication()
        app.launch()
        let home = app.buttons["nav.hosts"].firstMatch
        let titles = ["terminal": "终端", "files": "文件", "snippets": "片段", "settings": "设置", "hosts": "保险库"]
        @MainActor func title(_ page: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "page.title." + titles[page]!).firstMatch
        }
        let first = title("hosts")
        guard home.waitForExistence(timeout: 30), first.waitForExistence(timeout: 8) else {
            capture("startup")
            XCTFail("Missing vault or bottom navigation\n" + app.debugDescription)
            return
        }
        capture("vault")
        let baseline = home.frame
        let top = first.frame.midY
        for (index, page) in ["terminal", "files", "snippets", "settings", "hosts", "files", "hosts"].enumerated() {
            let button = app.buttons["nav." + page].firstMatch
            guard button.waitForExistence(timeout: 8), button.isHittable else {
                capture("missing-" + page)
                XCTFail("Missing tab \(page)\n" + app.debugDescription)
                return
            }
            button.tap()
            let header = title(page)
            guard header.waitForExistence(timeout: 8) else {
                capture("missing-title-" + page)
                XCTFail("Missing title \(page)\n" + app.debugDescription)
                return
            }
            if index < 5 { capture(page) }
            let bar = home.frame
            let position = header.frame
            print("Netcatty geometry \(page) \(position) \(bar)")
            XCTAssertTrue(button.isSelected, page)
            XCTAssertEqual(bar.midY, baseline.midY, accuracy: 1, page)
            XCTAssertEqual(bar.height, baseline.height, accuracy: 1, page)
            XCTAssertEqual(position.midY, top, accuracy: 2, page)
        }
        app.buttons["addHost"].firstMatch.tap()
        let telnet = app.buttons["Telnet"].firstMatch
        guard telnet.waitForExistence(timeout: 10) else {
            capture("missing-telnet")
            XCTFail("Missing protocol picker\n" + app.debugDescription)
            return
        }
        telnet.tap()
        capture("telnet")
        XCTAssertTrue(telnet.isSelected)
        XCTAssertTrue(app.staticTexts["telnet.warning"].firstMatch.waitForExistence(timeout: 6))
        app.buttons["cancelHost"].firstMatch.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 6))
        XCTAssertEqual(home.frame.midY, baseline.midY, accuracy: 1)
        let settings = app.buttons["nav.settings"].firstMatch
        settings.tap()
        let link = app.descendants(matching: .any).matching(identifier: "cloud.settings").firstMatch
        guard link.waitForExistence(timeout: 8) else {
            capture("missing-cloud")
            XCTFail("Cloud sync missing in Settings")
            return
        }
        if !link.isHittable { app.swipeUp() }
        link.tap()
        let automatic = app.descendants(matching: .any).matching(identifier: "cloud.automatic").firstMatch
        XCTAssertTrue(automatic.waitForExistence(timeout: 8))
        capture("cloud")
        home.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(automatic.waitForExistence(timeout: 8))
        XCTAssertEqual(home.frame.midY, baseline.midY, accuracy: 1)
    }
}

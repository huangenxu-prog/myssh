import XCTest

final class NavigationTests: XCTestCase {
    func testSwitchTabsWithUnsubmittedInput() throws {
        let app = XCUIApplication(bundleIdentifier: "com.huangenxu.myssh.preview")
        app.launch()
        let tabs = app.tabBars.firstMatch
        let local = tabs.buttons["本地"]
        XCTAssertTrue(local.waitForExistence(timeout: 20))
        local.tap()
        let dismiss = app.buttons["收起键盘"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35)).tap()
        app.typeText("echo preview")
        dismiss.tap()
        XCTAssertTrue(tabs.buttons["远程"].isHittable)
        tabs.buttons["远程"].tap()
        tabs.buttons["服务器"].tap()
        local.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35)).tap()
        app.typeText("2 > ~/Documents/tab-session.txt\n")
        dismiss.tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

import XCTest

/// Default CI checks only startup and the three main destinations; detailed cases require debug.
final class LaunchSmokeTests: XCTestCase {
    func testAppLaunchAndMainDestinations() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingDone", "YES", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["console.status"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["console.start"].exists)
        XCTAssertFalse(app.buttons["console.start"].isEnabled)
        app.tabBars.buttons["日志"].tap()
        XCTAssertTrue(app.buttons["logs.follow"].waitForExistence(timeout: 5))
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.mfi"].waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "smoke-settings"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

import XCTest

/// Default CI checks only startup and the three main destinations; detailed cases require debug.
final class LaunchSmokeTests: XCTestCase {
    func testPointSelectionDoesNotBecomeARoutePoint() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingDone", "YES", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US", "-appLanguage", "en"]
        app.launch()
        let start = app.buttons["console.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.34)).tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: start)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
        let coordinate = app.staticTexts["console.target.coordinates"].label
        let mode = app.segmentedControls["console.mode"]
        mode.buttons["Route"].tap()
        XCTAssertTrue(app.staticTexts["console.target.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["console.target.title"].label, "No Location Selected")
        XCTAssertFalse(start.isEnabled)
        mode.buttons["Point"].tap()
        XCTAssertTrue(start.isEnabled)
        XCTAssertEqual(app.staticTexts["console.target.coordinates"].label, coordinate)
    }

    func testConsoleButtonsRespondToTapAndLongPress() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingDone", "YES", "-AppleLanguages", "(zh-Hans)",
                               "-AppleLocale", "zh_CN", "-appLanguage", "zh-Hans"]
        app.launch()
        let start = app.buttons["console.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.34)).tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: start)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)

        // Right-side location arrow responds to a single tap immediately.
        app.buttons["console.device"].tap()
        let deviceHint = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@", "双击使用当前位置")).firstMatch
        XCTAssertTrue(deviceHint.waitForExistence(timeout: 5))

        // Long-pressing Start Location shows its hint without invoking startLocation().
        start.press(forDuration: 0.8)
        let startHint = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@", "启动定位，路径在系统采信后开始前进")).firstMatch
        XCTAssertTrue(startHint.waitForExistence(timeout: 5))
        XCTAssertTrue(start.label.contains("启动定位"))

        // A normal tap after the long press invokes startLocation() and transitions to Reconnect on Simulator.
        start.tap()
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "重新连接"), object: start)
        XCTAssertEqual(XCTWaiter.wait(for: [failed], timeout: 10), .completed)
    }

    func testAAOnboardingDisclaimerAndStatusPage() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingDone", "NO", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US", "-appLanguage", "en"]
        app.launch()
        let done = app.buttons["disclaimer.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 15), "unread disclaimer must open automatically")
        done.tap()
        let warning = app.alerts["Please read the entire disclaimer"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        warning.buttons.firstMatch.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let scroll = app.scrollViews["disclaimer.scroll"]
        let end = app.staticTexts["disclaimer.end"]
        let viewport = scroll.frame
        for _ in 0..<24 {
            if end.exists {
                let frame = end.frame
                if frame.minY >= viewport.minY && frame.maxY <= viewport.maxY + 1 { break }
            }
            scroll.swipeUp(velocity: XCUIGestureVelocity(rawValue: 5000))
        }
        XCTAssertTrue(end.isHittable)
        let read = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Read"), object: done)
        XCTAssertEqual(XCTWaiter.wait(for: [read], timeout: 5), .completed)
        done.tap()
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertTrue(next.isEnabled)
        XCTAssertFalse(app.switches["onboarding.consent"].exists)
        let welcome = XCTAttachment(screenshot: app.screenshot())
        welcome.name = "onboarding-next-disclaimer-english"
        welcome.lifetime = .keepAlways
        add(welcome)
        for number in 1...4 {
            XCTAssertTrue(app.navigationBars["Getting Started \(number)/6"].waitForExistence(timeout: 5))
            next.tap()
        }
        XCTAssertTrue(app.navigationBars["Getting Started 5/6"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Understand Location Status"].exists)
        let status = XCTAttachment(screenshot: app.screenshot())
        status.name = "onboarding-location-status-page"
        status.lifetime = .keepAlways
        add(status)
        next.tap()
        XCTAssertTrue(app.navigationBars["Getting Started 6/6"].waitForExistence(timeout: 5))
        XCTAssertTrue(next.label.contains("Get Started"))
        let install = app.buttons["onboarding.addLocationShortcut"]
        let guide = app.scrollViews.containing(.button, identifier: "onboarding.addLocationShortcut").firstMatch
        for _ in 0..<4 where !install.isHittable { guide.swipeUp() }
        XCTAssertTrue(install.isHittable, "the final page must offer the actual shortcut installation link")
    }

    func testAppLaunchAndMainDestinations() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingDone", "YES", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-appLanguage", "system"]
        app.launch()
        XCTAssertTrue(app.buttons["console.status"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["console.start"].exists)
        XCTAssertFalse(app.buttons["console.start"].isEnabled)
        app.buttons["console.status"].tap()
        let refresh = app.buttons["connection.refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.isHittable)
        XCTAssertFalse(refresh.isEnabled, "refreshing must not start a location session or fabricate adoption")
        let shortcut = app.buttons["connection.refresh.installShortcut"]
        for _ in 0..<3 where !shortcut.isHittable { app.swipeUp() }
        XCTAssertTrue(shortcut.isHittable)
        for _ in 0..<3 where !app.descendants(matching: .any)["connection.coordinatePolicy"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.descendants(matching: .any)["connection.coordinatePolicy"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["connection.adoption"].exists)
        let source = app.descendants(matching: .any)["connection.adoption"].value as? String ?? ""
        XCTAssertTrue(["来自配件", "其他来源"].contains(source))
        XCTAssertFalse(app.staticTexts["运行"].exists)
        let status = XCTAttachment(screenshot: app.screenshot())
        status.name = "smoke-location-status-labels"
        status.lifetime = .keepAlways
        add(status)
        app.navigationBars.buttons["完成"].tap()
        app.tabBars.buttons["日志"].tap()
        XCTAssertTrue(app.buttons["logs.follow"].waitForExistence(timeout: 5))
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.mfi"].waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "smoke-settings"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["settings.mfi"].tap()
        XCTAssertTrue(app.buttons["settings.importIdentity"].waitForExistence(timeout: 5))
        let mfi = XCTAttachment(screenshot: app.screenshot())
        mfi.name = "smoke-mfi-typography"
        mfi.lifetime = .keepAlways
        add(mfi)
    }

    func testLanguageSwitchAndPersistence() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingDone", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-appLanguage", "system"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Logs"].tap()
        XCTAssertTrue(app.segmentedControls["logs.filter"].buttons["All"].isSelected)
        app.tabBars.buttons["Settings"].tap()
        let language = app.buttons["settings.language"]
        for _ in 0..<4 where !language.isHittable { app.swipeUp() }
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.tap()
        app.buttons["language.zh-Hans"].tap()
        XCTAssertTrue(app.navigationBars["语言"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["控制台"].exists)
        app.tabBars.buttons["日志"].tap()
        XCTAssertTrue(app.segmentedControls["logs.filter"].buttons["全部"].isSelected)
        app.tabBars.buttons["设置"].tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "localization-chinese"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.terminate()
        // Remove the launch-time override: read the actual persisted selection this time.
        app.launchArguments = ["-onboardingDone", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["设置"].waitForExistence(timeout: 15))
        app.tabBars.buttons["设置"].tap()
        for _ in 0..<4 where !language.isHittable { app.swipeUp() }
        language.tap()
        app.buttons["language.en"].tap()
        XCTAssertTrue(app.navigationBars["Language"].waitForExistence(timeout: 5))
        let english = XCTAttachment(screenshot: app.screenshot())
        english.name = "localization-english"
        english.lifetime = .keepAlways
        add(english)
        app.buttons["language.system"].tap()
        XCTAssertTrue(app.tabBars.buttons["Console"].exists)
        app.navigationBars["Language"].buttons.element(boundBy: 0).tap()
        let export = app.buttons["settings.exportLogs"]
        for _ in 0..<4 where !export.isHittable { app.swipeUp() }
        XCTAssertTrue(export.label.contains("Export Logs"))
        app.tabBars.buttons["Console"].tap()
        XCTAssertTrue(app.buttons["console.start"].label.contains("Start Location"))
        app.buttons["console.status"].tap()
        let adoption = app.descendants(matching: .any)["connection.adoption"]
        XCTAssertTrue(adoption.waitForExistence(timeout: 5))
        XCTAssertTrue(["Accessory", "Other Source"].contains(adoption.value as? String ?? ""))
        XCTAssertFalse(app.staticTexts["Runtime"].exists)
        app.navigationBars.buttons["Done"].tap()
        let mode = app.segmentedControls["console.mode"]
        XCTAssertTrue(mode.buttons["Point"].exists)
        XCTAssertTrue(mode.buttons["Route"].exists)
        mode.buttons["Route"].tap()
        XCTAssertLessThanOrEqual(app.buttons["console.status"].frame.height, 54)
        let points = app.descendants(matching: .any)["console.metric.points"]
        XCTAssertTrue(points.waitForExistence(timeout: 5))
        let separated = NSPredicate { _, _ in points.frame.minY >= mode.frame.maxY - 1 }
        expectation(for: separated, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        let console = XCTAttachment(screenshot: app.screenshot())
        console.name = "localization-english-console"
        console.lifetime = .keepAlways
        add(console)

        app.buttons["console.mapStyle"].tap()
        let standardMap = app.buttons["mapStyle.option.standard"]
        XCTAssertTrue(standardMap.waitForExistence(timeout: 5), "menu anchoring must survive deferred geometry tracking")
        standardMap.tap()

        let handle = app.buttons["console.panel.toggle"]
        for _ in 0..<3 where handle.value as? String != "Full Screen" {
            handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: handle.frame.midX, dy: 130)))
        }
        let config = app.buttons["console.config"]
        let details = app.scrollViews["console.panel.details"]
        for _ in 0..<8 where !config.isHittable { details.swipeUp() }
        XCTAssertTrue(config.isHittable)
        XCTAssertTrue(config.label.contains("Location Config"))
        let gpx = app.buttons["console.gpx"], route = app.buttons["console.route"]
        XCTAssertTrue(gpx.isHittable)
        XCTAssertTrue(route.isHittable)
        XCTAssertEqual(config.frame.height, gpx.frame.height, accuracy: 1)
        XCTAssertEqual(config.frame.height, route.frame.height, accuracy: 1)
        XCTAssertEqual(config.frame.width, route.frame.width, accuracy: 1)
        let actions = XCTAttachment(screenshot: app.screenshot())
        actions.name = "localization-english-route-actions"
        actions.lifetime = .keepAlways
        add(actions)
        config.tap()
        XCTAssertTrue(app.navigationBars["Location Config"].waitForExistence(timeout: 5))
    }
}

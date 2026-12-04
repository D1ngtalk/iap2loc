import XCTest

/// Exercises the production map-first console and the real startup logs. No mock sessions, no
/// identity material or simulated running state. Hardware streaming requires a real iPhone.
final class InterfaceTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["-onboardingDone", "YES", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    }

    private func launch(accessibilitySize: Bool = false, extra: [String] = []) {
        app.launchArguments += extra
        app.launchArguments += ["-UIPreferredContentSizeCategoryName",
                                accessibilitySize ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launch()
        XCTAssertTrue(app.buttons["console.status"].waitForExistence(timeout: 20),
                      "the console did not appear")
    }

    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 1)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func mapElement() -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "console.map").firstMatch
    }

    private func reveal(_ element: XCUIElement) {
        let above = element.exists && !element.frame.isEmpty &&
            element.frame.midY < app.windows.firstMatch.frame.midY
        for down in [above, !above] {
            for _ in 0..<8 {
                if element.exists && element.isHittable { return }
                if down { app.swipeDown() } else { app.swipeUp() }
            }
        }
        XCTAssertTrue(element.isHittable)
    }

    private func openAppearance() {
        app.tabBars.buttons["设置"].tap()
        // Native scene restoration may reopen the previous destination after a relaunch.
        let option = app.buttons["appearance.light"]
        if !option.exists || !option.isHittable {
            let link = app.buttons["settings.appearance"]
            reveal(link)
            link.tap()
        }
        XCTAssertTrue(app.buttons["appearance.light"].waitForExistence(timeout: 5))
    }

    private func modeButton(_ title: String) -> XCUIElement {
        app.segmentedControls["console.mode"].buttons[title]
    }

    private func expandPanel() {
        let handle = app.buttons["console.panel.toggle"]
        if handle.label == "展开控制面板" { handle.tap() }
    }

    private func revealPanelAction(_ element: XCUIElement) {
        let mode = app.segmentedControls["console.mode"]
        if element.exists && !element.frame.isEmpty &&
            ((mode.exists && mode.frame.contains(element.frame)) || ["单点", "路径"].contains(element.label)) {
            XCTAssertTrue(element.isHittable, "the mode picker is pinned below the location action")
            return
        }
        expandPanel()
        let handle = app.buttons["console.panel.toggle"]
        func expandFull() {
            guard handle.value as? String != "全屏" else { return }
            let origin = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: handle.frame.midX, dy: handle.frame.midY))
            origin.press(forDuration: 0.15, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -min(500, max(0, handle.frame.midY - 44)))))
        }
        expandFull()
        let details = app.scrollViews["console.panel.details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        func visibleViewport() -> CGRect {
            // A downward scroll at the top now collapses to half. Overview controls remain
            // usable there, without a ScrollView in the normal portrait layout.
            if !details.exists { return app.otherElements["console.panel"].frame.insetBy(dx: 16, dy: 12) }
            let window = app.windows.firstMatch.frame
            let action = app.buttons["console.start"].frame
            let bottom = app.tabBars.firstMatch.frame.minY - 16
            if action.minY >= details.frame.minY && action.maxY >= details.frame.maxY {
                return details.frame.intersection(CGRect(x: window.minX, y: window.minY,
                    width: window.width, height: max(0, action.minY - window.minY - 8)))
            }
            let visibleCard = CGRect(x: window.minX, y: action.maxY + 12,
                                     width: window.width, height: max(0, bottom - action.maxY - 12))
            return details.frame.intersection(visibleCard)
        }
        func isVisible() -> Bool {
            guard element.exists else { return false }
            let frame = element.frame
            let viewport = visibleViewport()
            // XCUITest can throw while resolving an offscreen SwiftUI control's
            // activation point. Check geometry before asking it to synthesize a tap.
            return !frame.isEmpty && !frame.isNull && !frame.isInfinite && viewport.contains(frame)
        }
        for _ in 0..<12 {
            if isVisible() { return }
            if !details.exists {
                expandFull()
                XCTAssertTrue(details.waitForExistence(timeout: 5))
            }
            if element.exists && !element.frame.isEmpty {
                let viewport = visibleViewport()
                let frame = element.frame
                let delta = frame.minY < viewport.minY ? min(80, viewport.minY - frame.minY + 12)
                    : -min(80, max(20, frame.maxY - viewport.maxY + 12))
                let start = app.coordinate(withNormalizedOffset: .zero)
                    // Keep the vertical drag off sliders and trailing native switches.
                    .withOffset(CGVector(dx: viewport.minX + 3, dy: viewport.midY))
                let distance = min(abs(delta), max(20, viewport.height / 2 - 8)) * (delta < 0 ? -1 : 1)
                start.press(forDuration: 0.1,
                            thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                            withVelocity: .slow, thenHoldForDuration: 0.2)
            } else {
                details.swipeUp(velocity: .slow)
            }
        }
        if !isVisible() {
            print("Unreachable panel control: \(element.frame); panel size: \(String(describing: handle.value)); visible: \(visibleViewport())")
            capture("panel-action-not-visible")
        }
        XCTAssertTrue(isVisible(), "panel action must be fully visible before opening its sheet")
    }

    /// Taps a control that must present a sheet. A loaded runner occasionally swallows the first
    /// touch while the panel settles, so the tap is retried once; a second miss reports what was
    /// actually on screen instead of only "XCTAssertTrue failed".
    private func openSheet(_ control: XCUIElement, expecting element: XCUIElement,
                           timeout: TimeInterval = 8,
                           file: StaticString = #filePath, line: UInt = #line) {
        control.tap()
        if element.waitForExistence(timeout: timeout) { return }
        if control.exists && control.isHittable { control.tap() }
        XCTAssertTrue(element.waitForExistence(timeout: timeout),
                      "the sheet never appeared; navigation bars: \(app.navigationBars.count), "
                      + "config sheet: \(app.buttons["config.apply"].exists), "
                      + "route sheet: \(app.buttons["route.import"].exists)",
                      file: file, line: line)
    }

    private func selectCoordinate() {
        app.buttons["console.search"].tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("31.2304, 121.4737")
        XCTAssertTrue(app.buttons["search.useCoordinate"].waitForExistence(timeout: 5))
        app.buttons["search.useCoordinate"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "自定义坐标"))
            .firstMatch.waitForExistence(timeout: 5))
    }

    func testOffsetRangeAtDifferentZoomLevels() {
        launch()
        selectCoordinate()
        let selected = app.staticTexts["console.target.coordinates"].label
        setQuickSwitch("console.quick.randomOffset", enabled: true)
        let handle = app.buttons["console.panel.toggle"]
        if handle.label == "收起控制面板" { handle.tap() }
        capture("27-offset-50m-default-zoom")
        mapElement().pinch(withScale: 8, velocity: 2)
        capture("28-offset-50m-zoomed-in")
        mapElement().pinch(withScale: 0.125, velocity: -2)
        // Pinches are centred on the screen rather than the selected coordinate. Keep the
        // target in the viewport, then zoom out from that known camera position.
        app.buttons["console.recenter"].tap()
        mapElement().pinch(withScale: 0.125, velocity: -2)
        capture("29-offset-50m-zoomed-out")
        let visibleTarget = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (self.mapElement().value as? String)?.contains("目标标记") == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visibleTarget], timeout: 5), .completed,
                       "a small offset range must retain a visible target marker; map state: \(String(describing: mapElement().value))")
        XCTAssertEqual(app.staticTexts["console.target.coordinates"].label, selected)
    }

    private func waitForOnboardingPage(_ title: String) {
        let heading = app.staticTexts[title]
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard heading.exists else { return false }
            let frame = heading.frame
            let window = self.app.windows.firstMatch.frame
            return frame.minX >= window.minX + 18 && frame.maxX <= window.maxX - 18
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
    }

    private func checkOnboarding(appearance: String, prefix: String) {
        launch()
        openAppearance()
        app.buttons["appearance.\(appearance)"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let entry = app.buttons["settings.onboarding"]
        reveal(entry)
        entry.tap()
        XCTAssertTrue(app.navigationBars["新手引导 1/5"].waitForExistence(timeout: 5))
        readOnboardingDisclaimer()
        enableOnboardingConsent()
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.isEnabled, "the consent switch must enable the next step")
        capture("\(prefix)-onboarding-introduction")
        app.buttons["onboarding.next"].tap()
        XCTAssertTrue(app.buttons["onboarding.import"].waitForExistence(timeout: 5))
        waitForOnboardingPage("导入 MFi 身份")
        XCTAssertFalse(app.staticTexts["它是怎么工作的"].exists)
        capture("\(prefix)-onboarding-identity")
        app.buttons["onboarding.next"].tap()
        waitForOnboardingPage("使用单点模式")
        capture("\(prefix)-onboarding-point")
        app.buttons["onboarding.next"].tap()
        waitForOnboardingPage("使用路径模式")
        capture("\(prefix)-onboarding-path")
        app.buttons["onboarding.next"].tap()
        XCTAssertTrue(app.navigationBars["新手引导 5/5"].waitForExistence(timeout: 5))
        waitForOnboardingPage("让 iPhone 采信定位")
        XCTAssertFalse(app.buttons["onboarding.permission"].exists)
        let states = app.staticTexts["认识定位状态"]
        reveal(states)
        for title in ["未启动", "未认证", "未生效", "已生效"] { XCTAssertTrue(app.staticTexts[title].exists) }
        capture("\(prefix)-onboarding-system-location")
        app.buttons["onboarding.next"].tap()
        XCTAssertTrue(app.buttons["settings.onboarding"].waitForExistence(timeout: 5))
    }

    private func finishReadingDisclaimer() {
        let end = app.staticTexts["disclaimer.end"]
        let scroll = app.scrollViews["disclaimer.scroll"]
        let viewport = scroll.frame
        for _ in 0..<24 {
            let frame = end.frame
            if frame.minY >= viewport.minY && frame.maxY <= viewport.maxY + 1 { break }
            scroll.swipeUp(velocity: XCUIGestureVelocity(rawValue: 5000))
        }
        XCTAssertTrue(end.isHittable, "the full disclaimer must be scrolled to its end")
        let read = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "已阅读"), object: app.buttons["disclaimer.done"])
        XCTAssertEqual(XCTWaiter.wait(for: [read], timeout: 5), .completed)
    }

    private func readOnboardingDisclaimer() {
        let link = app.buttons["onboarding.disclaimer"]
        reveal(link)
        if link.value as? String == "已阅读" { return }
        link.tap()
        XCTAssertTrue(app.buttons["disclaimer.done"].waitForExistence(timeout: 5))
        finishReadingDisclaimer()
        app.buttons["disclaimer.done"].tap()
    }

    private func enableOnboardingConsent() {
        let toggle = app.switches["onboarding.consent"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let next = app.buttons["onboarding.next"]
        let native = toggle.children(matching: .switch).firstMatch
        let control = native.exists ? native : toggle
        if !next.isEnabled {
            let start = control.coordinate(withNormalizedOffset: CGVector(dx: native.exists ? 0.2 : 0.88, dy: 0.5))
            start.press(forDuration: 0.15,
                        thenDragTo: control.coordinate(withNormalizedOffset: CGVector(dx: native.exists ? 0.8 : 0.98, dy: 0.5)))
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: next)
        let result = XCTWaiter.wait(for: [enabled], timeout: 3)
        if result != .completed {
            capture("onboarding-consent-not-applied")
            print(app.debugDescription)
        }
        XCTAssertEqual(result, .completed)
    }

    func testAAAOnboardingBlocksConsentAndCloseUntilDisclaimerRead() {
        launch(extra: ["-onboardingDone", "NO"])
        app.buttons["onboarding.close"].tap()
        let alert = app.alerts["请完整阅读免责声明"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["好"].tap()
        let toggle = app.switches["onboarding.consent"]
        reveal(toggle)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["好"].tap()
        XCTAssertFalse(app.buttons["onboarding.next"].isEnabled)
        readOnboardingDisclaimer()
        XCTAssertEqual(app.buttons["onboarding.disclaimer"].value as? String, "已阅读")
        app.switches["onboarding.consent"].tap()
        let enabledAfterReading = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"),
                                                           object: app.buttons["onboarding.next"])
        XCTAssertEqual(XCTWaiter.wait(for: [enabledAfterReading], timeout: 5), .completed,
                       "a rejected unread tap must not desynchronize the switch after reading")
        app.switches["onboarding.consent"].tap()
        XCTAssertFalse(app.buttons["onboarding.next"].isEnabled)
        // Reading alone must allow closing, even before consent. Reopening retains that read.
        app.buttons["onboarding.close"].tap()
        XCTAssertTrue(app.buttons["console.status"].waitForExistence(timeout: 5))
        app.tabBars.buttons["设置"].tap()
        let entry = app.buttons["settings.onboarding"]
        reveal(entry)
        entry.tap()
        XCTAssertTrue(app.switches["onboarding.consent"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["onboarding.disclaimer"].value as? String, "已阅读")
        // A normal tap must work after a blocked attempt; dragging must not be necessary.
        app.switches["onboarding.consent"].tap()
        let nextEnabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"),
                                                  object: app.buttons["onboarding.next"])
        XCTAssertEqual(XCTWaiter.wait(for: [nextEnabled], timeout: 5), .completed)
        XCTAssertTrue(app.buttons["onboarding.next"].isEnabled)
        capture("53-disclaimer-reading-required")
        app.buttons["onboarding.close"].tap()
        XCTAssertTrue(app.buttons["settings.onboarding"].waitForExistence(timeout: 5))
    }

    func testOnboardingLight() { checkOnboarding(appearance: "light", prefix: "31") }
    func testOnboardingDark() { checkOnboarding(appearance: "dark", prefix: "32") }

    func testSingleLocationTapKeepsTheSelectedCoordinate() {
        launch()
        selectCoordinate()
        let target = app.staticTexts["console.target.coordinates"]
        let previous = target.label
        app.buttons["console.device"].tap()
        // Inspect the transient toast before issuing extra remote snapshot queries.
        let hint = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@", "双击使用当前位置")).firstMatch
        var hintShown = hint.waitForExistence(timeout: 2)
        if !hintShown {
            app.buttons["console.device"].tap()
            hintShown = hint.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(hintShown)
        XCTAssertEqual(target.label, previous, "single tap must not replace the selected coordinate")
        capture("33-location-single-tap")
    }

    func testQuickParametersStayInSyncWithFullForm() {
        launch()
        selectCoordinate()
        expandPanel()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "console.metric.accuracy").firstMatch.exists)
        let altitude = app.descendants(matching: .any).matching(identifier: "console.quick.altitude").firstMatch
        revealPanelAction(altitude)
        XCTAssertGreaterThanOrEqual(altitude.buttons.count, 2)
        XCTAssertFalse(app.staticTexts["纬度"].exists)
        app.buttons["console.quick.altitude.increase"].tap()
        let config = app.buttons["console.config"]
        revealPanelAction(config)
        openSheet(config, expecting: app.textFields["config.field.海拔 m"])
        let value = Double(app.textFields["config.field.海拔 m"].value as? String ?? "") ?? 0
        XCTAssertEqual(abs(value), 1, accuracy: 0.01)
        let accuracy = app.textFields["config.field.精度 m"]
        accuracy.tap()
        let previous = accuracy.value as? String ?? ""
        accuracy.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + "42")
        app.buttons["config.apply"].tap()
        revealPanelAction(altitude)
        capture("34-quick-parameters")
        let precision = app.descendants(matching: .any).matching(identifier: "console.quick.accuracy").firstMatch
        revealPanelAction(precision)
        let showsValue = precision.label.contains("42") ||
            (precision.value as? String)?.contains("42") == true ||
            precision.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "42")).firstMatch.exists
        XCTAssertTrue(showsValue, "the full form must update the quick precision control")
    }

    private func setQuickSwitch(_ id: String, enabled: Bool) {
        let toggle = app.switches[id]
        revealPanelAction(toggle)
        func state() -> String? {
            let native = toggle.children(matching: .switch).firstMatch
            return (native.exists ? native.value : toggle.value) as? String
        }
        let desired = enabled ? "1" : "0"
        for _ in 0..<2 {
            if state() == desired { return }
            let native = toggle.children(matching: .switch).firstMatch
            let frame = native.exists ? native.frame : toggle.frame
            let from = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.minX + frame.width * (enabled ? 0.2 : 0.8), dy: frame.midY))
            let to = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.minX + frame.width * (enabled ? 0.8 : 0.2), dy: frame.midY))
            from.press(forDuration: 0.1, thenDragTo: to)
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                state() == desired
            }, object: nil)
            if XCTWaiter.wait(for: [changed], timeout: 2) == .completed { return }
        }
        capture("quick-switch-not-changed")
        XCTAssertEqual(state(), desired, "the real random switch must reach the requested state")
    }

    func testAutomaticAccuracyAndManualAltitudeStayInSync() {
        launch()
        selectCoordinate()
        let altitude = app.buttons["console.quick.altitude.decrease"]
        revealPanelAction(altitude)
        XCTAssertFalse(app.switches["console.quick.randomAltitude"].exists)
        XCTAssertFalse(app.switches["console.quick.randomAccuracy"].exists)
        altitude.tap()
        XCTAssertEqual(app.staticTexts["console.quick.altitude.value"].label, "-1.0 m")
        app.buttons["console.quick.altitude.increase"].tap()
        XCTAssertEqual(app.staticTexts["console.quick.altitude.value"].label, "0.0 m")
        let accuracy = app.buttons["console.quick.accuracy.increase"]
        revealPanelAction(accuracy)
        accuracy.tap()
        XCTAssertEqual(app.staticTexts["console.quick.accuracy.value"].label, "1.0 m")
        app.buttons["console.quick.accuracy.decrease"].tap()
        XCTAssertEqual(app.staticTexts["console.quick.accuracy.value"].label, "自动")
        accuracy.tap()
        XCTAssertEqual(app.staticTexts["console.quick.accuracy.value"].label, "1.0 m")
        capture("35-quick-automatic-parameters")
        let config = app.buttons["console.config"]
        revealPanelAction(config)
        openSheet(config, expecting: app.textFields["config.field.纬度"])
        XCTAssertEqual(Double(app.textFields["config.field.精度 m"].value as? String ?? ""), 1)
        XCTAssertEqual(Double(app.textFields["config.field.海拔 m"].value as? String ?? ""), 0)
        app.navigationBars.buttons["取消"].tap()
    }

    func testFullFormRandomRangesRemainAvailable() {
        launch()
        selectCoordinate()
        let config = app.buttons["console.config"]
        revealPanelAction(config)
        openSheet(config, expecting: app.textFields["config.field.纬度"])
        for (id, range) in [("accuracy", "精度最小"), ("altitude", "高度最小")] {
            let toggle = app.switches["config.random.\(id)"]
            reveal(toggle)
            // Locate the actual native thumb after each Form layout transition.
            let field = app.textFields["config.field.\(range)"]
            if toggle.value as? String != "1" {
                let native = toggle.children(matching: .switch).firstMatch
                let control = native.exists ? native : toggle
                control.coordinate(withNormalizedOffset: CGVector(dx: native.exists ? 0.25 : 0.92, dy: 0.5)).tap()
                if !field.waitForExistence(timeout: 2) {
                    // Keep the requested state when previous UI cases restored this setting.
                    reveal(toggle)
                    if toggle.value as? String != "1" {
                        let start = control.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
                        start.press(forDuration: 0.1,
                            thenDragTo: control.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
                    }
                }
            }
            let expanded = field.waitForExistence(timeout: 5)
            if !expanded {
                print("Random toggle: \(toggle.debugDescription)")
                capture("random-range-switch-not-applied")
            }
            XCTAssertTrue(expanded, "enabling the native switch must reveal its range fields")
        }
        for (id, value) in [("高度最小", 5.0), ("高度最大", 20.0), ("精度最小", 3.0), ("精度最大", 12.0)] {
            let field = app.textFields["config.field.\(id)"]
            reveal(field)
            XCTAssertEqual(Double(field.value as? String ?? ""), value)
        }
        app.buttons["config.apply"].tap()
        let altitude = app.buttons["console.quick.altitude.increase"]
        revealPanelAction(altitude)
        XCTAssertFalse(altitude.isEnabled)
        let height = Double(app.staticTexts["console.quick.altitude.value"].label.replacingOccurrences(of: " m", with: "")) ?? -1
        XCTAssertGreaterThanOrEqual(height, 5)
        XCTAssertLessThanOrEqual(height, 20)
        let accuracy = app.buttons["console.quick.accuracy.increase"]
        revealPanelAction(accuracy)
        XCTAssertFalse(accuracy.isEnabled)
        let precision = Double(app.staticTexts["console.quick.accuracy.value"].label.replacingOccurrences(of: " m", with: "")) ?? -1
        XCTAssertGreaterThanOrEqual(precision, 3)
        XCTAssertLessThanOrEqual(precision, 12)
        capture("36-full-form-random-ranges")
    }

    func testQuickRadiusSliderStaysInSync() {
        launch()
        openAppearance()
        app.buttons["appearance.dark"].tap()
        app.tabBars.buttons["控制台"].tap()
        selectCoordinate()
        let selected = app.staticTexts["console.target.coordinates"].label
        let slider = app.sliders["console.quick.jitter"]
        XCTAssertFalse(slider.exists)
        setQuickSwitch("console.quick.randomOffset", enabled: true)
        revealPanelAction(slider)
        slider.adjust(toNormalizedSliderPosition: 0.2)
        let radiusLabel = app.staticTexts["console.quick.jitter.value"].label
        let radius = Double(radiusLabel.replacingOccurrences(of: " m", with: "")) ?? 0
        XCTAssertGreaterThan(radius, 0)
        XCTAssertLessThanOrEqual(radius, 50)
        revealPanelAction(app.buttons["console.quick.altitude.increase"])
        app.buttons["console.quick.altitude.increase"].tap()
        XCTAssertEqual(app.staticTexts["console.target.coordinates"].label, selected)
        revealPanelAction(slider)
        slider.adjust(toNormalizedSliderPosition: 0)
        let decreaseRadius = app.buttons["console.quick.jitter.decrease"]
        revealPanelAction(decreaseRadius)
        for _ in 0..<10 {
            if app.staticTexts["console.quick.jitter.value"].label == "0.0 m" { break }
            decreaseRadius.tap()
        }
        decreaseRadius.tap()
        XCTAssertTrue(slider.exists, "zero radius must not close the front-end switch")
        XCTAssertEqual(app.staticTexts["console.quick.jitter.value"].label, "0.0 m")
        let offset = app.switches["console.quick.randomOffset"]
        let native = offset.switches.firstMatch
        XCTAssertEqual((native.exists ? native.value : offset.value) as? String, "1")
        capture("37-offset-zero-enabled")
        slider.adjust(toNormalizedSliderPosition: 1)
        revealPanelAction(app.buttons["console.quick.jitter.increase"])
        // Native slider automation can stop short of the endpoint on Liquid Glass.
        // Reach the cap through the real stepper, then verify one more tap is clamped.
        for _ in 0..<10 {
            if app.staticTexts["console.quick.jitter.value"].label == "50.0 m" { break }
            app.buttons["console.quick.jitter.increase"].tap()
        }
        app.buttons["console.quick.jitter.increase"].tap()
        XCTAssertEqual(app.staticTexts["console.quick.jitter.value"].label, "50.0 m")
        XCTAssertEqual(app.staticTexts["console.target.coordinates"].label, selected)
        capture("38-offset-50m")
        let config = app.buttons["console.config"]
        revealPanelAction(config)
        openSheet(config, expecting: app.textFields["config.field.纬度"])
        let radiusField = app.textFields["config.field.半径 m"]
        reveal(radiusField)
        XCTAssertEqual(Double(radiusField.value as? String ?? "") ?? -1, 50, accuracy: 0.1)
        app.navigationBars.buttons["取消"].tap()
        setQuickSwitch("console.quick.randomOffset", enabled: false)
        XCTAssertFalse(slider.exists)
        XCTAssertFalse(app.staticTexts["console.quick.jitter.value"].exists)
        app.buttons["console.panel.toggle"].tap()
        setQuickSwitch("console.quick.randomOffset", enabled: true)
        XCTAssertEqual(app.staticTexts["console.quick.jitter.value"].label, "50.0 m")
    }

    func testFreshLaunchAndMapStyles() {
        launch()
        XCTAssertEqual(app.staticTexts["console.target.title"].label, "未选择位置")
        XCTAssertFalse(app.buttons["console.start"].isEnabled)
        XCTAssertLessThan(app.buttons["console.search"].frame.midY, app.buttons["console.status"].frame.midY)
        XCTAssertFalse(app.buttons["console.logs"].exists)
        XCTAssertFalse(app.buttons["console.settings"].exists)
        let styleButton = app.buttons["console.mapStyle"]
        let recenter = app.buttons["console.recenter"]
        let device = app.buttons["console.device"]
        if app.windows.firstMatch.frame.height < 750 {
            XCTAssertEqual(styleButton.frame.midY, recenter.frame.midY, accuracy: 2)
            XCTAssertEqual(recenter.frame.midY, device.frame.midY, accuracy: 2)
        } else {
            XCTAssertLessThan(styleButton.frame.maxY, recenter.frame.minY)
            XCTAssertLessThan(recenter.frame.maxY, device.frame.minY)
        }
        styleButton.tap()
        let options = app.descendants(matching: .any).matching(identifier: "console.mapStyle.options").firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertLessThan(options.frame.width, app.windows.firstMatch.frame.width * 0.85)
        let satellite = app.buttons["卫星"]
        XCTAssertTrue(satellite.waitForExistence(timeout: 5))
        let menuReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = satellite.frame
            return !frame.isEmpty && !frame.isInfinite && satellite.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [menuReady], timeout: 5), .completed)
        capture("39-map-style-glass-menu")
        satellite.tap()
        XCTAssertFalse(app.buttons["mapStyle.option.satellite"].exists)
        XCTAssertTrue(mapElement().waitForExistence(timeout: 15))
        let appliedStyle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let map = self.mapElement()
            return map.exists && (map.value as? String)?.hasPrefix("卫星，") == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [appliedStyle], timeout: 15), .completed,
                       "native map style: \(String(describing: mapElement().value))")
        XCTAssertTrue(mapElement().exists)
        capture("40-map-satellite")
        app.buttons["console.mapStyle"].tap()
        app.buttons["标准"].tap()
    }

    func testPointSelectionAfterOffsetEdits() {
        launch()
        selectCoordinate()
        setQuickSwitch("console.quick.randomOffset", enabled: true)
        let slider = app.sliders["console.quick.jitter"]
        revealPanelAction(slider)
        slider.adjust(toNormalizedSliderPosition: 0.3)
        let selected = app.staticTexts["console.target.coordinates"].label
        let handle = app.buttons["console.panel.toggle"]
        if handle.label == "收起控制面板" { handle.tap() }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.staticTexts["console.target.coordinates"].label != selected
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        capture("41-point-after-offset")
    }

    func testFirstOnboardingCompletionAllowsImmediateMapPicking() {
        launch(extra: ["-onboardingDone", "NO"])
        XCTAssertTrue(app.navigationBars["新手引导 1/5"].waitForExistence(timeout: 10))
        readOnboardingDisclaimer()
        enableOnboardingConsent()
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.isEnabled)
        for page in 1...5 {
            XCTAssertTrue(app.navigationBars["新手引导 \(page)/5"].waitForExistence(timeout: 5))
            next.tap()
        }
        let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if permission.waitForExistence(timeout: 3) {
            let allow = permission.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "使用 App 时", "While Using")).firstMatch
            (allow.exists ? allow : permission.buttons.firstMatch).tap()
        }
        XCTAssertFalse(app.buttons["onboarding.next"].exists)
        XCTAssertEqual(app.staticTexts["console.target.title"].label, "未选择位置")
        XCTAssertTrue(mapElement().waitForExistence(timeout: 10))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.buttons["console.start"].isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed,
                       "first map pick must work without touching the mode selector")
        capture("48-first-onboarding-map-pick")
    }

    func testDisclaimerLinksOpenTheBundledDocument() {
        launch(extra: ["-onboardingDone", "NO"])
        let link = app.buttons["onboarding.disclaimer"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        reveal(link)
        let mustRead = link.value as? String != "已阅读"
        link.tap()
        XCTAssertTrue(app.staticTexts["iap2loc 免责声明与安全须知"].waitForExistence(timeout: 5))
        capture("50-disclaimer-onboarding")
        if mustRead { finishReadingDisclaimer() }
        app.buttons["disclaimer.done"].tap()
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 5))
        app.buttons["关闭"].tap()
        app.tabBars.buttons["设置"].tap()
        let settingsLink = app.buttons["settings.disclaimer"]
        reveal(settingsLink)
        settingsLink.tap()
        XCTAssertTrue(app.staticTexts["iap2loc 免责声明与安全须知"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Disclaimer and Safety Notice"].exists)
        capture("51-disclaimer-settings")
        app.buttons["disclaimer.done"].tap()
    }

    func testModeAndPathSegmentsSupportPressAndSlide() {
        launch()
        let point = modeButton("单点")
        let path = modeButton("路径")
        point.press(forDuration: 0.7, thenDragTo: path)
        XCTAssertTrue(app.buttons["console.route.undo"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["console.metric.arrival"].exists ||
                      app.otherElements["console.metric.arrival"].exists)
        let loop = app.segmentedControls["console.path.loop"]
        revealPanelAction(loop)
        loop.buttons["路径循环"].press(forDuration: 0.7, thenDragTo: loop.buttons["到终点停止"])
        XCTAssertTrue(loop.buttons["到终点停止"].isSelected)
        let speed = app.segmentedControls["console.path.speedMode"]
        revealPanelAction(speed)
        speed.buttons["行走"].press(forDuration: 0.7, thenDragTo: speed.buttons["驾车"])
        XCTAssertTrue(app.staticTexts["200 km/h"].waitForExistence(timeout: 5))
        path.press(forDuration: 0.7, thenDragTo: point)
        XCTAssertFalse(app.buttons["console.route.undo"].exists)
        XCTAssertEqual(app.buttons["console.search"].label, "搜索地点或输入经纬度")
        capture("52-native-segment-slide")
    }

    func testPathControlsAndClear() {
        launch()
        selectCoordinate()
        expandPanel()
        let path = modeButton("路径")
        revealPanelAction(path)
        path.tap()
        let pathToolbar = app.buttons["console.route.undo"]
        if !pathToolbar.waitForExistence(timeout: 3) {
            revealPanelAction(path)
            path.tap()
        }
        XCTAssertTrue(pathToolbar.waitForExistence(timeout: 5), "path mode must be applied before adding map vertices")
        XCTAssertEqual(app.buttons["console.panel.toggle"].value as? String, "半屏")
        XCTAssertFalse(app.segmentedControls["console.path.loop"].exists)
        XCTAssertLessThanOrEqual(app.sliders["console.path.progress"].frame.maxY, app.tabBars.firstMatch.frame.minY - 16)
        app.buttons["console.panel.toggle"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.34)).tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.37)).tap()
        XCTAssertTrue(app.buttons["console.route.undo"].isEnabled)
        XCTAssertTrue(app.buttons["console.route.fit"].isEnabled)
        expandPanel()
        let mode = app.segmentedControls["console.path.speedMode"]
        revealPanelAction(mode)
        let driving = mode.buttons["驾车"]
        let speedApplied = NSPredicate { _, _ in
            self.app.staticTexts["console.path.speed.value"].label == "60 km/h"
        }
        driving.tap()
        if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: speedApplied, object: nil)], timeout: 3) != .completed {
            revealPanelAction(mode)
            driving.tap()
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: speedApplied, object: nil)], timeout: 5), .completed)
        let custom = mode.buttons["自定义"]
        custom.tap()
        let speed = app.sliders["console.path.speed"]
        if !speed.waitForExistence(timeout: 3) {
            revealPanelAction(mode)
            custom.tap()
        }
        XCTAssertTrue(speed.waitForExistence(timeout: 5), "custom mode must be applied before scrolling to its slider")
        revealPanelAction(speed)
        XCTAssertTrue(speed.exists)
        XCTAssertFalse(app.staticTexts["速度模式"].exists)
        setQuickSwitch("console.path.jitter.toggle", enabled: true)
        XCTAssertTrue(app.sliders["console.path.jitter"].waitForExistence(timeout: 5))
        let realism = app.switches["console.path.realism"]
        setQuickSwitch("console.path.realism", enabled: true)
        XCTAssertEqual(realism.value as? String, "1")
        let progress = app.sliders["console.path.progress"]
        revealPanelAction(progress)
        progress.adjust(toNormalizedSliderPosition: 0.5)
        let progressLabel = app.staticTexts["console.path.progress.value"].label
        XCTAssertTrue(progressLabel.contains("% / "))
        let percentage = progressLabel.components(separatedBy: "%")[0]
        XCTAssertGreaterThan(Double(percentage) ?? 0, 0)
        XCTAssertLessThan(Double(percentage) ?? 100, 100)
        capture("42-path-speed-jitter")
        app.buttons["console.route.clear"].tap()
        XCTAssertEqual(app.staticTexts["console.target.title"].label, "未选择位置")
        XCTAssertTrue(app.buttons["console.route.undo"].isEnabled)
        XCTAssertFalse(app.buttons["console.start"].isEnabled)
    }

    func testDrawingFavoritesAndModeRoundTrip() {
        launch()
        func chooseMode(_ title: String, pathMode: Bool) {
            let segment = modeButton(title)
            revealPanelAction(segment)
            segment.tap()
            func applied() -> XCTNSPredicateExpectation {
                XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    self.app.buttons["console.route.draw"].exists == pathMode
                }, object: nil)
            }
            // Native segmented controls can ignore a touch while their containing
            // panel settles after a mode change or sheet dismissal. Retry once,
            // then require the actual toolbar state before editing the map.
            if XCTWaiter.wait(for: [applied()], timeout: 3) != .completed {
                segment.tap()
                XCTAssertEqual(XCTWaiter.wait(for: [applied()], timeout: 5), .completed)
            }
        }
        // The mode picker is pinned even when collapsed. Switch before expanding
        // so the tap cannot target its previous frame during the panel animation.
        chooseMode("路径", pathMode: true)
        app.buttons["console.route.draw"].tap()
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.34))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.42))
        origin.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        let drawn = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.staticTexts["console.target.title"].label == "手绘路径"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [drawn], timeout: 5), .completed)
        app.buttons["console.route.draw"].tap()
        app.buttons["console.route.clear"].press(forDuration: 0.8)
        XCTAssertEqual(app.staticTexts["console.target.title"].label, "手绘路径", "holding an icon must show help without clearing")
        app.buttons["console.favorite"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let name = "轨迹-" + String(UUID().uuidString.prefix(6))
        alert.textFields.firstMatch.tap()
        alert.textFields.firstMatch.typeText(name)
        alert.buttons["保存"].tap()
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (self.app.buttons["console.favorite"].value as? String) == "已收藏"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
        app.buttons["console.route.clear"].tap()
        app.buttons["console.route.undo"].tap()
        XCTAssertEqual(app.staticTexts["console.target.title"].label, "手绘路径")
        app.buttons["console.route.clear"].tap()
        app.buttons["console.search"].tap()
        let favorite = app.buttons.containing(.staticText, identifier: name).firstMatch
        reveal(favorite)
        favorite.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
        chooseMode("单点", pathMode: false)
        if app.buttons["console.panel.toggle"].label == "收起控制面板" {
            app.buttons["console.panel.toggle"].tap()
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.43, dy: 0.35)).tap()
        XCTAssertEqual(app.staticTexts["console.target.title"].label, "已选择位置")
        chooseMode("路径", pathMode: true)
        if app.buttons["console.panel.toggle"].label == "收起控制面板" {
            app.buttons["console.panel.toggle"].tap()
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.39)).tap()
        XCTAssertTrue(app.buttons["console.route.draw"].exists)
        XCTAssertEqual(app.buttons["console.favorite"].value as? String, "未收藏", "adding a vertex must edit the restored track")
        capture("44-drawing-favorites-mode-roundtrip")
    }

    func testUnselectedParametersAndSpeedRanges() {
        launch()
        expandPanel()
        let altitude = app.buttons["console.quick.altitude.increase"]
        revealPanelAction(altitude)
        XCTAssertTrue(altitude.isEnabled)
        altitude.tap()
        XCTAssertFalse(app.buttons["console.start"].isEnabled)
        let path = modeButton("路径")
        revealPanelAction(path)
        path.tap()
        XCTAssertTrue(app.buttons["console.route.clear"].waitForExistence(timeout: 5))
        for id in ["console.route.clear", "console.route.undo", "console.route.fit", "console.route.draw"] {
            XCTAssertTrue(app.buttons[id].isEnabled)
        }
        let profile = app.segmentedControls["console.path.speedMode"]
        revealPanelAction(profile)
        XCTAssertTrue(app.sliders["console.path.speed"].exists, "walking also has a speed slider")
        profile.buttons["驾车"].tap()
        XCTAssertTrue(app.staticTexts["200 km/h"].waitForExistence(timeout: 5))
        profile.buttons["自定义"].tap()
        XCTAssertTrue(app.staticTexts["500 km/h"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["console.start"].isEnabled)
        capture("45-unselected-speed-ranges")
    }

    func testConfigurationTransferEntries() {
        launch()
        app.tabBars.buttons["设置"].tap()
        let entry = app.buttons["settings.config"]
        // Small drags cannot fling past this single row between the Runtime and Appearance sections.
        for _ in 0..<12 {
            if entry.isHittable { break }
            let window = app.windows.firstMatch.frame
            let frame = entry.frame
            let down = !frame.isEmpty && frame.midY < window.midY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: down ? 120 : -120)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        if !entry.isHittable {
            print("Configuration entry: \(entry.debugDescription); navigation: \(app.navigationBars.debugDescription)")
            capture("configuration-entry-unreachable")
        }
        XCTAssertTrue(entry.isHittable)
        entry.tap()
        XCTAssertTrue(app.buttons["settings.config.import"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.config.export"].exists)
        capture("43-config-transfer")
        app.navigationBars.buttons.firstMatch.tap()
    }

    func testConsoleSelectionPathAndSearch() {
        launch()
        XCTAssertTrue(mapElement().exists)
        XCTAssertTrue(app.buttons["console.search"].isHittable)
        XCTAssertTrue(app.buttons["console.status"].isHittable)
        capture("01-console")

        // Expand the panel and verify the second half of the card.
        expandPanel()
        XCTAssertTrue(modeButton("单点").waitForExistence(timeout: 5))
        capture("02-console-expanded")

        // Search accepts coordinates as well as place names.
        app.buttons["console.search"].tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("31.2304, 121.4737")
        let useCoordinate = app.buttons["search.useCoordinate"]
        XCTAssertTrue(useCoordinate.waitForExistence(timeout: 5))
        capture("03-search")
        useCoordinate.tap()

        // The panel should now show the picked target and keep the map interactive.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "自定义坐标"))
            .firstMatch.waitForExistence(timeout: 5))
        capture("04-target-selected")

        // A tap on the map applies a new point immediately (no separate "apply" button).
        app.buttons["console.panel.toggle"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36)).tap()
        XCTAssertTrue(app.buttons["console.start"].exists)

        // Path mode exposes its route entry points in the expanded panel.
        expandPanel()
        let path = modeButton("路径")
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        revealPanelAction(path)
        path.tap()
        XCTAssertTrue(app.buttons["console.route.undo"].waitForExistence(timeout: 5))
        capture("05-path-mode")

        revealPanelAction(app.buttons["console.route"])
        openSheet(app.buttons["console.route"], expecting: app.buttons["route.import"])
        capture("06-route-sheet")
        app.navigationBars.buttons["完成"].tap()

        // Clearing the target must disable the primary action and show the empty state.
        app.buttons["console.search.clear"].tap()
        XCTAssertTrue(app.staticTexts["console.target.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["console.target.title"].label, "未选择位置")
        XCTAssertTrue(app.buttons["console.start"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["console.start"].isEnabled)
        XCTAssertFalse(app.buttons["console.search.clear"].exists)
        capture("19-target-cleared")
    }

    /// Exercise the genuine unsupported-endpoint response. Never turn an unavailable endpoint into
    /// a successful running screenshot; the on-device checklist covers actual streaming.
    func testUnavailableEndpointFeedback() {
        launch()
        XCTAssertFalse(app.buttons["console.start"].isEnabled)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).tap()
        XCTAssertTrue(app.buttons["console.start"].isEnabled)
        app.buttons["console.start"].tap()
        XCTAssertTrue(app.buttons["console.start"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["console.status"].label, "定位状态：未认证")
        capture("07-endpoint-unavailable")
        app.buttons["console.status"].tap()
        XCTAssertTrue(app.navigationBars["定位状态"].waitForExistence(timeout: 5))
        let connection = app.descendants(matching: .any).matching(identifier: "connection.link").firstMatch
        XCTAssertTrue(connection.waitForExistence(timeout: 5))
        XCTAssertEqual(connection.value as? String, "端点不可用")
        capture("08-connection-sheet")
        let diagnostics = app.buttons["connection.coordinates"]
        reveal(diagnostics)
        diagnostics.tap()
        XCTAssertTrue(app.navigationBars["定位坐标诊断"].waitForExistence(timeout: 5))
        let copy = app.buttons["connection.copyCoordinates"]
        reveal(copy)
        capture("30-location-coordinate-diagnostics")
        copy.tap()
        let copied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已复制定位诊断"), object: copy)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 5), .completed)
    }

    func testParameterValidationAndCancel() {
        launch()
        selectCoordinate()
        let config = app.buttons["console.config"]
        revealPanelAction(config)
        openSheet(config, expecting: app.textFields["config.field.纬度"])
        let latitude = app.textFields["config.field.纬度"]
        XCTAssertTrue(latitude.waitForExistence(timeout: 5))
        let original = latitude.value as? String ?? ""
        latitude.tap()
        latitude.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "91")
        app.buttons["config.apply"].tap()
        XCTAssertTrue(app.staticTexts["config.validation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["定位参数"].exists, "invalid coordinates must keep the form open")
        capture("17-invalid-coordinate")
        app.navigationBars.buttons["取消"].tap()
        revealPanelAction(config)
        openSheet(config, expecting: latitude)
        XCTAssertEqual(latitude.value as? String, original, "cancel must restore the unapplied draft")
        capture("18-parameters")
        app.navigationBars.buttons["取消"].tap()
    }

    func testLogsAndSettings() {
        launch()
        app.tabBars.buttons["日志"].tap()
        XCTAssertTrue(app.buttons["logs.follow"].waitForExistence(timeout: 5))
        capture("09-logs")
        app.buttons["logs.follow"].tap()
        XCTAssertTrue(app.staticTexts["已暂停滚动 · 日志仍在记录"].exists)
        app.buttons["logs.follow"].tap()
        app.segmentedControls.buttons["异常"].tap()
        app.segmentedControls.buttons["全部"].tap()

        let entry = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "log.entry."))
            .firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        let entryID = entry.identifier
        app.buttons["日志操作"].tap()
        app.buttons["清空显示"].tap()
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !self.app.descendants(matching: .any).matching(identifier: entryID).firstMatch.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 5), .completed)

        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.identity"].waitForExistence(timeout: 5))
        capture("10-settings")
        app.buttons["settings.identity"].tap()
        XCTAssertTrue(app.navigationBars["配件身份"].waitForExistence(timeout: 5))
        capture("11-accessory-identity")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["settings.mfi"].tap()
        XCTAssertTrue(app.buttons["settings.importIdentity"].waitForExistence(timeout: 5))
        capture("12-mfi")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let runtime = app.buttons["settings.runtime"]
        reveal(runtime)
        runtime.tap()
        let verboseRow = app.switches["settings.verbose"]
        XCTAssertTrue(verboseRow.waitForExistence(timeout: 5))
        // Form exposes a labelled wrapper plus its native UISwitch. Operate on the
        // native child when present, so hit testing and value assertions use one control.
        let nativeSwitch = verboseRow.children(matching: .switch).firstMatch
        let verbose = nativeSwitch.exists ? nativeSwitch : verboseRow
        let before = verbose.value as? String
        XCTAssertTrue(verbose.isHittable)
        print("Runtime switch before tap: value=\(String(describing: before)), frame=\(verbose.frame), tree=\(verbose.debugDescription)")
        dragSwitch(verbose, to: before != "1", native: nativeSwitch.exists)
        print("Runtime switch after tap: native=\(String(describing: verbose.value)), row=\(String(describing: verboseRow.value)), tree=\(verboseRow.debugDescription)")
        capture("26-runtime-toggled")
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (verbose.value as? String) != before
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        let enabled = verbose.value as? String
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["settings.runtime"].tap()
        XCTAssertTrue(verbose.waitForExistence(timeout: 5))
        XCTAssertEqual(verbose.value as? String, enabled, "运行偏好应在返回后保留")
        dragSwitch(verbose, to: before == "1", native: nativeSwitch.exists)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (verbose.value as? String) == before
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
        capture("13-runtime")
    }

    private func dragSwitch(_ control: XCUIElement, to enabled: Bool, native: Bool) {
        let left: CGFloat = native ? 0.2 : 0.88
        let right: CGFloat = native ? 0.8 : 0.98
        let start = control.coordinate(withNormalizedOffset: CGVector(dx: enabled ? left : right, dy: 0.5))
        start.press(forDuration: 0.15,
                    thenDragTo: control.coordinate(withNormalizedOffset: CGVector(dx: enabled ? right : left, dy: 0.5)))
    }

    func testContinuousPanelDrag() {
        launch()
        let handle = app.buttons["console.panel.toggle"]
        let initialY = handle.frame.midY
        let screen = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let origin = screen.withOffset(CGVector(dx: handle.frame.midX, dy: initialY))
        origin.press(forDuration: 0.15, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -min(320, initialY - 100))))
        XCTAssertEqual(handle.label, "收起控制面板")
        XCTAssertLessThan(handle.frame.midY, initialY)
        if handle.value as? String != "全屏" {
            let upper = screen.withOffset(CGVector(dx: handle.frame.midX, dy: handle.frame.midY))
            upper.press(forDuration: 0.15, thenDragTo: upper.withOffset(CGVector(dx: 0, dy: -min(400, max(0, handle.frame.midY - 44)))))
        }
        XCTAssertEqual(handle.value as? String, "全屏")
        XCTAssertFalse(app.buttons["console.mapStyle"].exists)
        XCTAssertFalse(app.buttons["console.device"].exists)
        XCTAssertGreaterThanOrEqual(handle.frame.minY, app.buttons["console.status"].frame.maxY)
        capture("20-panel-drag-expanded")
        let expanded = screen.withOffset(CGVector(dx: handle.frame.midX, dy: handle.frame.midY))
        expanded.press(forDuration: 0.15, thenDragTo: expanded.withOffset(CGVector(dx: 0, dy: min(360, app.windows.firstMatch.frame.maxY - handle.frame.midY - 60))))
        XCTAssertEqual(handle.label, "展开控制面板")

    }

    func testPointHalfPanelFollowsOffsetAndExpandsFromContent() {
        launch()
        let panel = app.otherElements["console.panel"]
        let bottom = panel.frame.maxY
        let handle = app.buttons["console.panel.toggle"]
        handle.tap()
        XCTAssertEqual(handle.value as? String, "半屏")
        XCTAssertEqual(panel.frame.maxY, bottom, accuracy: 2)
        let closedTop = panel.frame.minY
        let toggle = app.switches["console.quick.randomOffset"]
        XCTAssertTrue(toggle.isHittable)
        XCTAssertFalse(app.buttons["console.quick.altitude.increase"].exists)
        XCTAssertFalse(app.buttons["console.config"].exists)
        let switchFrame = toggle.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: switchFrame.maxX - 25, dy: switchFrame.midY)).tap()
        let slider = app.sliders["console.quick.jitter"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        XCTAssertLessThan(panel.frame.minY, closedTop)
        XCTAssertEqual(panel.frame.maxY, bottom, accuracy: 2)
        XCTAssertLessThanOrEqual(slider.frame.maxY, panel.frame.maxY - 10)
        capture("46-point-half-offset")
        let offsetHalfTop = panel.frame.minY
        let overview = app.descendants(matching: .any).matching(identifier: "console.point.overview").firstMatch
        let origin = overview.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2))
        origin.press(forDuration: 0.15, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -120)))
        let full = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            handle.value as? String == "全屏"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [full], timeout: 5), .completed)
        XCTAssertEqual(panel.frame.maxY, bottom, accuracy: 2)
        XCTAssertTrue(app.buttons["console.quick.altitude.increase"].exists)
        XCTAssertLessThanOrEqual(app.segmentedControls["console.mode"].frame.height, 46)
        capture("47-point-full-from-content")
        let details = app.scrollViews["console.panel.details"]
        let pull = details.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.15))
        pull.press(forDuration: 0.15, thenDragTo: pull.withOffset(CGVector(dx: 0, dy: 140)))
        XCTAssertEqual(handle.value as? String, "全屏", "the first pull at the top must only arm collapse")
        pull.press(forDuration: 0.15, thenDragTo: pull.withOffset(CGVector(dx: 0, dy: 140)))
        let half = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            handle.value as? String == "半屏"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [half], timeout: 5), .completed,
                       "the second pull from the full menu's top must stop at half")
        XCTAssertFalse(app.buttons["console.quick.altitude.increase"].exists)
        XCTAssertEqual(panel.frame.maxY, bottom, accuracy: 2)
        let settledHalf = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(panel.frame.minY - offsetHalfTop) < 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settledHalf], timeout: 5), .completed)
        handle.tap()
        let minimum = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            handle.value as? String == "最小" && panel.frame.minY > offsetHalfTop + 20
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [minimum], timeout: 5), .completed)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap()
        let picked = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.buttons["console.start"].isEnabled
        }, object: nil)
        let result = XCTWaiter.wait(for: [picked], timeout: 5)
        if result != .completed {
            capture("point-pick-after-collapse-failed")
            print(app.debugDescription)
        }
        XCTAssertEqual(result, .completed,
                       "enabling offset in full and collapsing must leave the map editable")
        capture("49-full-to-half-and-map-pick")
    }

    func testAppearancePersistence() {
        launch()
        openAppearance()
        app.buttons["appearance.light"].tap()
        XCTAssertEqual(app.buttons["appearance.light"].value as? String, "已选择")
        capture("21-appearance-light")
        app.tabBars.buttons["控制台"].tap()
        capture("22-console-light")
        app.tabBars.buttons["日志"].tap()
        capture("23-logs-light")
        app.terminate()
        app.launch()
        openAppearance()
        XCTAssertEqual(app.buttons["appearance.light"].value as? String, "已选择")
        app.buttons["appearance.dark"].tap()
        app.tabBars.buttons["控制台"].tap()
        capture("24-console-dark")
        app.tabBars.buttons["设置"].tap()
        app.buttons["appearance.system"].tap()
        XCTAssertEqual(app.buttons["appearance.system"].value as? String, "已选择")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        // Scroll to the bottom brand signature; it replaces the separate About entry.
        reveal(app.staticTexts["settings.version"])
        XCTAssertTrue(app.staticTexts["settings.version"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["关于 iap2loc"].exists)
        capture("25-settings-footer")
    }

    func testAccessibilityTextAndLandscape() {
        launch(accessibilitySize: true)
        let start = app.buttons["console.start"]
        XCTAssertTrue(start.exists)
        capture("14-console-accessibility")
        let actionFrame = (start.exists ? start : app.buttons["console.busy"]).frame
        XCTAssertGreaterThanOrEqual(actionFrame.minX, 0)
        XCTAssertLessThanOrEqual(actionFrame.maxX, app.windows.firstMatch.frame.maxX)
        XCTAssertLessThanOrEqual(actionFrame.maxY, app.tabBars.firstMatch.frame.minY)

        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.identity"].waitForExistence(timeout: 5))
        capture("15-settings-accessibility")
        app.tabBars.buttons["控制台"].tap()

        app.terminate()
        app.launchArguments.removeLast(2)
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let drawer = app.buttons["console.panel.drawer"]
        XCTAssertTrue(drawer.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["console.start"].exists, "landscape starts with the drawer hidden")
        let style = app.buttons["console.mapStyle"]
        let recenter = app.buttons["console.recenter"]
        let device = app.buttons["console.device"]
        XCTAssertTrue(device.isHittable)
        XCTAssertLessThan(style.frame.maxY, recenter.frame.minY)
        XCTAssertLessThan(recenter.frame.maxY, device.frame.minY)
        let grip = drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.15, thenDragTo: grip.withOffset(CGVector(dx: -180, dy: 0)))
        XCTAssertTrue(app.buttons["console.start"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.buttons["console.start"].frame.midX, app.windows.firstMatch.frame.midX)
        XCTAssertTrue(app.buttons["console.search"].isHittable)
        capture("16-console-landscape")
    }
}

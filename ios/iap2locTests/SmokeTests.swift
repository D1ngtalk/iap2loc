import ActivityKit
import CoreMedia
import CoreLocation
import XCTest
import Combine
import SwiftUI
@testable import iap2loc

/// Proves the test bundle is hosted by the app and can reach its symbols.
final class SmokeTests: XCTestCase {
    @MainActor
    func testActivityRefreshWaitsForForegroundWindow() async {
        var checks = 0
        let opened = await AppModel.waitForRefreshWindow(attempts: 3) {
            checks += 1
            return checks == 2
        }
        XCTAssertTrue(opened)
        XCTAssertEqual(checks, 2)
        let timedOut = await AppModel.waitForRefreshWindow(attempts: 1) { false }
        XCTAssertFalse(timedOut)
    }

    @MainActor
    func testActivityPointTitleAndSpeedSteps() {
        let point = GeoPoint(31.23075, 121.482402)
        XCTAssertEqual(AppModel.activityPointName("  上海  "), "上海")
        XCTAssertNil(AppModel.activityPointName(" "))
        XCTAssertEqual(AppModel.activityCoordinates(point), "31.23, 121.48")
        XCTAssertEqual(AppModel.activityCoordinates(GeoPoint(-12.456, 30)), "-12.46, 30.00")
        XCTAssertEqual(AppModel.activitySpeed(15, increase: false, range: 0...20), 10)
        XCTAssertEqual(AppModel.activitySpeed(10, increase: true, range: 0...20), 15)
        XCTAssertEqual(AppModel.activitySpeed(18, increase: true, range: 0...20), 20)
        XCTAssertEqual(AppModel.activitySpeed(7, increase: false, range: 5...200), 5)
    }

    func testPiPWaitsForFramesAndRetriesOnlyBeforeWillStart() {
        var gate = PiPStartupGate()
        gate.enqueued(at: 0)
        XCTAssertFalse(gate.shouldRequest(at: 0.04, starting: false))
        gate.enqueued(at: 0.05)
        gate.enqueued(at: 0.1)
        XCTAssertFalse(gate.shouldRequest(at: 0.1, starting: false))
        XCTAssertTrue(gate.shouldRequest(at: 0.16, starting: false))
        XCTAssertFalse(gate.shouldRequest(at: 0.3, starting: false))
        var accepted = gate
        XCTAssertFalse(accepted.shouldRequest(at: 0.7, starting: true))
        XCTAssertTrue(gate.shouldRequest(at: 0.7, starting: false))
        XCTAssertFalse(gate.shouldRequest(at: 1.3, starting: false))
    }

    @MainActor
    func testRefreshRetriesOnlyAStalledPlayerOnce() async {
        typealias Result = LocationRefreshController.LaunchResult
        for first in [Result.started, .failed, .cancelled, .timeout] {
            var attempts = [Int]()
            let result = await LocationRefreshController.launchVideo { number in
                attempts.append(number)
                return number == 1 ? first : .started
            }
            XCTAssertEqual(attempts, first == .timeout ? [1, 2] : [1])
            XCTAssertEqual(result, first == .timeout ? .started : first)
        }
        var count = 0
        let failure = await LocationRefreshController.launchVideo { _ in
            count += 1
            return .timeout
        }
        XCTAssertEqual(failure, .timeout)
        XCTAssertEqual(count, 2)
    }

    @MainActor
    func testRefreshVideoAndStatusSeparation() throws {
        let snapshot = LocationStatusSnapshot(status: .ineffective, observedAt: Date(), validUntil: nil)
        XCTAssertEqual(snapshot.activityURL?.host, "console")
        var preview = snapshot
        preview.refreshURL = URL(string: "iap2loc://refresh/test")
        XCTAssertEqual(preview.activityURL?.host, "refresh")
        XCTAssertNil(snapshot.refreshURL)
        if #available(iOS 16.2, *) {
            XCTAssertNil(snapshot.refreshAlert(previous: .effective, background: true))
            for previous in LocationStatus.allCases {
                XCTAssertNil(preview.refreshAlert(previous: previous, background: false))
                XCTAssertEqual(preview.refreshAlert(previous: previous, background: true) != nil, previous == .effective)
            }
            XCTAssertNil(preview.refreshAlert(previous: nil, background: true))
            preview.status = .effective
            XCTAssertNil(preview.refreshAlert(previous: .effective, background: true))
        }
        var state = LocationRefreshState()
        let now = Date()
        state.start()
        state.observe(servicesEnabled: false, airplaneEnabled: nil, adopted: false, now: now)
        XCTAssertEqual(RefreshVideo.remaining(state, now: now), 20)
        XCTAssertEqual(RefreshVideo.remaining(state, now: now.addingTimeInterval(19.5)), 1)
        XCTAssertEqual(RefreshVideo.remaining(state, now: now.addingTimeInterval(21)), 0)
        for width in [320, 375, 402, 440] {
            let size = RefreshVideo.canvas(width: CGFloat(width))
            XCTAssertEqual(size.width, CGFloat(width - 24))
            XCTAssertLessThanOrEqual(size.height, 62)
            XCTAssertLessThan(68 + size.height, 134)
            let frame = try XCTUnwrap(RefreshVideo.frame(state, size: size, now: now))
            XCTAssertTrue(frame.isValid)
            XCTAssertEqual(frame.numSamples, 1)
        }
    }

    func testAdoptionRequiresWrittenPointWithinReportedRadius() throws {
        let now = Date()
        let fix = try XCTUnwrap(ReportedLocation(coordinate: CLLocationCoordinate2D(latitude: 31, longitude: 121),
            accuracy: 10, timestamp: now, producedByAccessory: true, simulatedBySoftware: false, now: now))
        var input = LocationStatusInput(credentialsValid: true, authenticationRejected: false, connected: true,
                                        running: true, fix: fix, connectionBeganAt: now, distanceMeters: nil, radiusMeters: 5)
        XCTAssertEqual(input.resolve(at: now).status, .ineffective)
        input.distanceMeters = 5
        XCTAssertEqual(input.resolve(at: now).status, .effective)
        input.distanceMeters = 5.001
        XCTAssertEqual(input.resolve(at: now).status, .ineffective)
        input.radiusMeters = 10
        XCTAssertEqual(input.resolve(at: now).status, .effective)
        input.radiusMeters = nil
        XCTAssertEqual(input.resolve(at: now).status, .ineffective)
        input.radiusMeters = 5
        input.distanceMeters = .nan
        XCTAssertEqual(input.resolve(at: now).status, .ineffective)
    }

    func testSentPointUsesEncodedMinutes() throws {
        var sent: Nmea.Frame?
        _ = Nmea.encode(latitude: -26.23869000, longitude: 119.47155600, altitudeMeters: nil,
                        bearingDegrees: nil, speedMetersPerSecond: nil, accuracyMeters: 5,
                        quality: 1, satellites: 8, utc: Date(), encodedFrame: { sent = $0 })
        let frame = try XCTUnwrap(sent)
        XCTAssertEqual(frame.accuracy, 5)
        XCTAssertEqual(frame.altitude, 0)
        let point = frame.point
        XCTAssertEqual(point.latitude, -26.23869, accuracy: 1e-9)
        XCTAssertEqual(point.longitude, 119.4715566667, accuracy: 1e-9)
    }

    func testAdoptionRangeTracksSentAccuracyAndRouteVelocity() {
        let point = GeoPoint(31, 121)
        let fast = Nmea.Frame(point: point, accuracy: 3, altitude: 0, speedMps: 25)
        XCTAssertEqual(fast.adoptionRadius(isRoute: false), 3)
        XCTAssertEqual(fast.adoptionRadius(isRoute: true), 50)
        let slow = Nmea.Frame(point: point, accuracy: 20, altitude: 0, speedMps: 1)
        XCTAssertEqual(slow.adoptionRadius(isRoute: false), 20)
        XCTAssertEqual(slow.adoptionRadius(isRoute: true), 5)
    }

    func testRouteActivityRoundTrip() throws {
        var state = LocationStatusSnapshot(status: .effective, observedAt: Date(), validUntil: nil)
        state.route = .init(progress: 35, arrival: "18:32", speedKmh: 5, paused: false, session: "test")
        let data = try JSONEncoder().encode(state)
        XCTAssertLessThan(data.count, 4096)
        XCTAssertEqual(try JSONDecoder().decode(LocationStatusSnapshot.self, from: data), state)
    }

    func testRefreshRequiresTwentySecondsThenFiveSecondsAndAnObservedAirplaneMode() throws {
        let start = Date(timeIntervalSince1970: 1000)
        var state = LocationRefreshState(); state.start()
        state.observe(servicesEnabled: true, airplaneEnabled: nil, adopted: false, now: start)
        XCTAssertEqual(state.phase, .disableServices)
        state.observe(servicesEnabled: false, airplaneEnabled: nil, adopted: false, now: start)
        XCTAssertEqual(state.deadline, start.addingTimeInterval(20))
        state.observe(servicesEnabled: false, airplaneEnabled: nil, adopted: false, now: start.addingTimeInterval(19))
        XCTAssertEqual(state.phase, .countdown)
        state = try JSONDecoder().decode(LocationRefreshState.self, from: JSONEncoder().encode(state))
        state.observe(servicesEnabled: false, airplaneEnabled: nil, adopted: false, now: start.addingTimeInterval(20))
        XCTAssertEqual(state.phase, .enableServices)
        state.observe(servicesEnabled: true, airplaneEnabled: nil, adopted: false, now: start.addingTimeInterval(21))
        XCTAssertEqual(state.phase, .verifying)
        XCTAssertEqual(state.verificationBeganAt, start.addingTimeInterval(21))
        state.observe(servicesEnabled: true, airplaneEnabled: nil, adopted: false, now: start.addingTimeInterval(25.9))
        XCTAssertEqual(state.phase, .verifying)
        state.observe(servicesEnabled: true, airplaneEnabled: nil, adopted: false, now: start.addingTimeInterval(26))
        XCTAssertEqual(state.phase, .enableAirplane)
        for mode in [Optional<Bool>.none, .some(false)] {
            state.observe(servicesEnabled: true, airplaneEnabled: mode, adopted: false, now: start.addingTimeInterval(30))
            XCTAssertEqual(state.phase, .enableAirplane, "unknown is not evidence of airplane mode")
        }
        state.observe(servicesEnabled: true, airplaneEnabled: true, adopted: false, now: start.addingTimeInterval(31))
        XCTAssertEqual(state.phase, .disableServices)
        XCTAssertEqual(state.attempt, 2)
        state.observe(servicesEnabled: false, airplaneEnabled: true, adopted: false, now: start.addingTimeInterval(32))
        state.observe(servicesEnabled: true, airplaneEnabled: true, adopted: false, now: start.addingTimeInterval(52))
        state.observe(servicesEnabled: true, airplaneEnabled: true, adopted: true, now: start.addingTimeInterval(53))
        XCTAssertEqual(state.phase, .succeeded)
        XCTAssertNil(state.deadline)
    }

    func testRefreshRestartsAnInterruptedCountdownAndAllowsCancellation() {
        let now = Date()
        var state = LocationRefreshState(); state.start()
        state.observe(servicesEnabled: false, airplaneEnabled: nil, adopted: false, now: now)
        state.observe(servicesEnabled: true, airplaneEnabled: nil, adopted: false, now: now.addingTimeInterval(10))
        XCTAssertEqual(state.phase, .disableServices)
        XCTAssertNil(state.deadline)
        state.observe(servicesEnabled: false, airplaneEnabled: nil, adopted: false, now: now.addingTimeInterval(15))
        XCTAssertEqual(state.deadline, now.addingTimeInterval(35))
        state.cancel()
        XCTAssertFalse(state.phase.isActive)
        state.observe(servicesEnabled: false, airplaneEnabled: true, adopted: true, now: now.addingTimeInterval(100))
        XCTAssertEqual(state.phase, .cancelled)
    }

    func testShortcutRunsTheNameFromTheSuppliedShareLink() throws {
        let components = try XCTUnwrap(URLComponents(url: LocationSettingsShortcut.runURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "shortcuts")
        XCTAssertEqual(components.host, "run-shortcut")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "name" })?.value, "打开定位服务")
        XCTAssertEqual(LocationSettingsShortcut.installURL.lastPathComponent, "53090711dfc74f57a1d9d41d1c81cf18")
    }

    @MainActor
    func testRoutePrimaryActionHeightIsStableBeforeAndAfterStreaming() throws {
        let driver = LayoutSessionDriver()
        let coordinator = AccessoryCoordinator(driver: driver, unavailableReason: { nil }, startReporting: {}, stopReporting: {})
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "iap2loc.layout." + UUID().uuidString
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: directory); defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(store: defaults); settings.liveActivities = false
        let model = AppModel(documentsDirectory: directory, appSettings: settings, startServices: false, accessoryCoordinator: coordinator)
        model.setMode(.path)
        model.addRoutePoint(latitude: 31, longitude: 121)
        model.addRoutePoint(latitude: 31.01, longitude: 121.01)
        func height() -> CGFloat {
            let panel = ControlPanel(model: model, size: .constant(.minimum), fullHeight: 700,
                offsetEnabled: .constant(false), onConfig: {}, onRoute: {}, onImportGPX: {}, onFavorite: {}, onClear: {})
            return UIHostingController(rootView: panel).sizeThatFits(in: CGSize(width: 340, height: 800)).height
        }
        let before = height()
        model.startLocation()
        var session = SessionSnapshot(id: "layout", label: "test", stage: .streaming, link: "Normal", sent: 1,
            error: nil, hasIdentity: true, identification: .accepted, authenticationFailed: false, subscribed: true, authenticated: true)
        let position = LocationSession.SentPosition()
        session.sentPosition = position
        model.sessions = [session]
        coordinator.refresh(snapshots: [session])
        model.setSceneActive(false)
        XCTAssertNil(model.sentPoint)
        let moved = GeoPoint(31.005, 121.005)
        position.record(.init(point: moved, accuracy: 7, altitude: 25, speedMps: 20))
        model.setSceneActive(false)
        XCTAssertEqual(model.sentPoint, moved)
        XCTAssertNotEqual(model.sentPoint, model.route.first?.point)
        XCTAssertEqual(model.locationState, .running)
        XCTAssertEqual(height(), before, accuracy: 1)
        model.stopLocation()
    }

    private final class LayoutSessionDriver: AccessorySessionManaging {
        var snapshots: [SessionSnapshot] = []
        func open(rate: Int, completion: @escaping () -> Void) { completion() }
        func close(completion: @escaping () -> Void) { completion() }
    }

    @MainActor
    func testSlowSessionSamplingLeavesTheMainThreadResponsiveAndDoesNotQueuePolls() async {
        let started = expectation(description: "background sampling started")
        let heartbeat = expectation(description: "main thread remains responsive")
        let finished = expectation(description: "sample delivered")
        let release = DispatchSemaphore(value: 0)
        let sampler = SessionSnapshotSampler {
            XCTAssertFalse(Thread.isMainThread)
            started.fulfill()
            if release.wait(timeout: .now() + 15) == .timedOut { XCTFail("sample was not released") }
            return []
        }
        var completions = 0
        sampler.sample { _ in
            XCTAssertTrue(Thread.isMainThread)
            completions += 1
            finished.fulfill()
        }
        // A loaded simulator may defer a utility queue. Measure main-thread responsiveness
        // only after the read has actually begun, while it is blocked on the semaphore.
        await fulfillment(of: [started], timeout: 10)
        for _ in 0..<10 { sampler.sample { _ in XCTFail("a pending sample must coalesce later polls") } }
        DispatchQueue.main.async { heartbeat.fulfill() }
        await fulfillment(of: [heartbeat], timeout: 2)
        XCTAssertEqual(completions, 0)
        release.signal()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(completions, 1)
    }

    @MainActor
    func testDatumSwitchPreservesSentTargetAndUndoHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(documentsDirectory: directory, startServices: false)
        let point = GeoPoint(26.23869, 119.471556)
        let native = Gcj02.fromWgs(point)
        let now = Date()
        func fix(_ point: GeoPoint) throws -> ReportedLocation {
            try XCTUnwrap(ReportedLocation(coordinate: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude),
                accuracy: 5, timestamp: now, producedByAccessory: true, now: now))
        }
        var gcj = MapDatum()
        let raw = try fix(point)
        let shifted = try fix(native)
        XCTAssertTrue(gcj.observe(system: raw, map: shifted, now: now))
        var wgs = MapDatum()
        XCTAssertTrue(wgs.observe(system: raw, map: raw, now: now))

        model.setPoint(fromMap: native.latitude, longitude: native.longitude)
        model.applyVerifiedMapDatum(gcj)
        XCTAssertLessThan(Geo.distance(model.targetPoint, point), 0.2)
        model.setPoint(fromMap: native.latitude, longitude: native.longitude)
        let target = model.targetPoint
        model.applyVerifiedMapDatum(wgs)
        XCTAssertEqual(model.mapDatum.projection, .wgs84)
        XCTAssertEqual(model.targetPoint, target)
        model.applyVerifiedMapDatum(gcj)
        XCTAssertEqual(model.targetPoint, target)

        model.setMode(.path)
        model.addRoutePoint(fromMap: native.latitude, longitude: native.longitude)
        model.addRoutePoint(fromMap: native.latitude + 0.01, longitude: native.longitude)
        let route = model.route
        model.applyVerifiedMapDatum(wgs)
        XCTAssertEqual(model.route, route)
        model.undoRoutePoint()
        XCTAssertEqual(model.route.first?.point, route.first?.point)
    }

    @MainActor
    func testPointSelectionNeverSeedsAnEmptyRoute() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(documentsDirectory: directory, startServices: false)
        model.setPoint(latitude: 31, longitude: 121, name: "Point selection")
        model.setMode(.path)
        XCTAssertTrue(model.route.isEmpty)
        XCTAssertFalse(model.targetSelected)
        XCTAssertNil(model.targetName)
        model.addRoutePoint(latitude: 32, longitude: 122)
        model.addRoutePoint(latitude: 32.01, longitude: 122.01)
        let route = model.route
        model.setMode(.point)
        XCTAssertTrue(model.targetSelected)
        XCTAssertEqual(model.target.latitude, 31)
        XCTAssertEqual(model.target.longitude, 121)
        XCTAssertEqual(model.targetName, "Point selection")
        model.setMode(.path)
        XCTAssertEqual(model.route, route)
        XCTAssertEqual(model.route.first?.point, GeoPoint(32, 122))
    }

    @MainActor
    func testIdleRefreshDoesNotRepublishUnchangedSnapshots() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(documentsDirectory: directory, startServices: false)
        model.refresh()
        var targetUpdates = 0, sessionUpdates = 0
        let target = model.$target.dropFirst().sink { _ in targetUpdates += 1 }
        let sessions = model.$sessions.dropFirst().sink { _ in sessionUpdates += 1 }
        for _ in 0..<10 { model.refresh() }
        XCTAssertEqual(targetUpdates, 0)
        XCTAssertEqual(sessionUpdates, 0)
        model.manager.target.apply(TargetUpdate(latitude: 32, longitude: 122))
        model.refresh()
        XCTAssertEqual(model.target.latitude, 32)
        XCTAssertEqual(targetUpdates, 1, "real changes must still reach the UI immediately")
        withExtendedLifetime([target, sessions]) {}
    }

    @MainActor
    func testProjectedRouteRefreshesAfterEdits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(documentsDirectory: directory, startServices: false)
        model.route = [RouteVertex(GeoPoint(31, 121)), RouteVertex(GeoPoint(32, 122))]
        XCTAssertEqual(model.mapRouteCoordinates.count, 2)
        XCTAssertEqual(model.mapRouteCoordinates[1].latitude, 32)
        model.route[1] = RouteVertex(GeoPoint(33, 123))
        XCTAssertEqual(model.mapRouteCoordinates[1].latitude, 33)
        model.route.removeAll()
        XCTAssertTrue(model.mapRouteCoordinates.isEmpty)
    }

    func testLazyDisclaimerRequiresItsRealEndMarkerToBeVisible() {
        let viewport = CGRect(x: 0, y: 100, width: 390, height: 600)
        XCTAssertFalse(DisclaimerReadingProgress.endMarkerIsVisible(.zero, in: viewport))
        XCTAssertFalse(DisclaimerReadingProgress.endMarkerIsVisible(
            CGRect(x: 20, y: 690, width: 200, height: 20), in: viewport))
        XCTAssertTrue(DisclaimerReadingProgress.endMarkerIsVisible(
            CGRect(x: 20, y: 680, width: 200, height: 20), in: viewport))
    }

    func testLanguageResolutionAndPersistence() throws {
        let suite = "iap2loc.language.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppLanguageStore(defaults: defaults)
        XCTAssertEqual(settings.selection, .system)
        XCTAssertEqual(AppLanguage.system.resolvedCode(preferredLanguages: ["en-US"]), "en")
        XCTAssertEqual(AppLanguage.system.resolvedCode(preferredLanguages: ["zh-Hant-TW", "en"]), "zh-Hans")
        XCTAssertEqual(AppLanguage.system.resolvedCode(preferredLanguages: ["fr-FR"]), "en")
        XCTAssertEqual(AppLanguage.system.resolvedCode(preferredLanguages: []), "en")
        settings.selection = .english
        XCTAssertEqual(AppLanguageStore(defaults: defaults).selection, .english)
        XCTAssertEqual(AppLanguage.english.resolvedCode(preferredLanguages: ["zh-Hans"]), "en")
        settings.selection = .simplifiedChinese
        XCTAssertEqual(AppLanguageStore(defaults: defaults).selection, .simplifiedChinese)
        settings.selection = .system
        XCTAssertEqual(AppLanguageStore(defaults: defaults).selection, .system)
    }

    func testLocalizedResourcesAndRuntimeValues() {
        XCTAssertEqual(L10n.text("控制台", languageCode: "en"), "Console")
        XCTAssertEqual(L10n.text("控制台", languageCode: "zh-Hans"), "控制台")
        XCTAssertEqual(L10n.text("控制台", languageCode: "unsupported"), "Console")
        let name = "User's {1} place 中文"
        XCTAssertEqual(L10n.text("定位到\(name)", languageCode: "en"), "Set target to " + name)
        XCTAssertEqual(L10n.text("配置已导入，共 \(3) 个收藏位置", languageCode: "en"),
                       "Configuration imported with 3 favorites")
        XCTAssertEqual(LocationStatus.effective.localizedTitle(languageCode: "en"), "Effective")
    }

    func testTheAppModuleIsLinked() {
        // Bundle.main is the host app, so this also proves the test bundle runs inside it.
        XCTAssertEqual(Bundle.main.bundleIdentifier, "io.github.d1ngtalk.iap2loc")
        XCTAssertNotNil(Bundle(for: AppModel.self))
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") as? Bool, true,
                       "the installed app must opt in to faster ProMotion frame pacing")
    }

    /// ios-iap2-virtual-endpoint.md §13.2: the detect marker may be exchanged only once. The app's
    /// own probe would consume the echo and leave Iap2Link's Detect waiting for a second marker, so
    /// it must stay off unless someone deliberately turns it on for diagnosis.
    func testTheEndpointProbeIsOffByDefault() {
        let options = VirtualAccessoryOptions()
        XCTAssertFalse(options.probe)
        XCTAssertFalse(options.probeRequired)
    }

    /// The three enum values the document calls "empirical": connection 0, transport 5, protocol 4.
    func testTheVirtualEndpointUsesTheDocumentedEnumValues() {
        let options = VirtualAccessoryOptions()
        XCTAssertEqual(options.connectionType, 0)
        XCTAssertEqual(options.transportType, 5)
        XCTAssertEqual(options.protocolType, 4)
    }

    func testButtonHintGateAllowsShortTapsAndSuppressesTrailingTapAfterLongPress() {
        var gate = ButtonHintGate()
        // Short tap without long press executes normally.
        gate.beginPress()
        XCTAssertTrue(gate.consumeTap())

        // Long press fires hint once and suppresses the trailing tap on touch-up.
        gate.beginPress()
        XCTAssertTrue(gate.fireHint())
        XCTAssertFalse(gate.fireHint())
        XCTAssertFalse(gate.consumeTap())

        // Next tap after long press executes normally again.
        XCTAssertTrue(gate.consumeTap())

        // Dragging off after a long press (no touch-up tap) recovers on the next press.
        gate.beginPress()
        XCTAssertTrue(gate.fireHint())
        gate.beginPress()
        XCTAssertTrue(gate.consumeTap())

        // Explicit touch end also clears suppression.
        gate.beginPress()
        XCTAssertTrue(gate.fireHint())
        gate.endTouch()
        XCTAssertTrue(gate.consumeTap())
    }

    func testDoubleTapDetectorSeparatesSingleAndDoubleTaps() {
        var detector = DoubleTapDetector(window: 0.35)
        XCTAssertFalse(detector.registerTap(at: 10.0))
        XCTAssertTrue(detector.registerTap(at: 10.25))
        // Third tap starts a fresh sequence.
        XCTAssertFalse(detector.registerTap(at: 10.40))
        // Tap outside window starts a fresh sequence.
        XCTAssertFalse(detector.registerTap(at: 11.00))
        // Long-press reset prevents pairing with a prior tap.
        detector.reset()
        XCTAssertFalse(detector.registerTap(at: 11.10))
    }
}

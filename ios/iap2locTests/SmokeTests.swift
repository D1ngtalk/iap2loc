import XCTest
import Combine
@testable import iap2loc

/// Proves the test bundle is hosted by the app and can reach its symbols.
final class SmokeTests: XCTestCase {
    @MainActor
    func testSlowSessionSamplingLeavesTheMainThreadResponsiveAndDoesNotQueuePolls() async {
        let started = expectation(description: "background sampling started")
        let heartbeat = expectation(description: "main thread remains responsive")
        let finished = expectation(description: "sample delivered")
        let release = DispatchSemaphore(value: 0)
        let sampler = SessionSnapshotSampler {
            XCTAssertFalse(Thread.isMainThread)
            started.fulfill()
            _ = release.wait(timeout: .now() + 5)
            return []
        }
        var completions = 0
        sampler.sample { _ in
            XCTAssertTrue(Thread.isMainThread)
            completions += 1
            finished.fulfill()
        }
        for _ in 0..<10 { sampler.sample { _ in XCTFail("a pending sample must coalesce later polls") } }
        DispatchQueue.main.async { heartbeat.fulfill() }
        await fulfillment(of: [started, heartbeat], timeout: 2)
        XCTAssertEqual(completions, 0)
        release.signal()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(completions, 1)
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
}

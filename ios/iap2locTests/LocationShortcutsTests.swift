import AppIntents
import Foundation
import XCTest
@testable import iap2loc

final class LocationShortcutsTests: XCTestCase {

    // MARK: - 1. StartCoordinateLocationIntent

    @MainActor
    func testStartCoordinateLocationAppliesWGS84AndStartsSession() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        let intent = StartCoordinateLocationIntent(
            latitude: 31.2304,
            longitude: 121.4737,
            coordinateSystem: .wgs84,
            altitude: 18.5
        )
        _ = try await intent.perform()

        XCTAssertEqual(harness.model.draft.mode, .point)
        XCTAssertTrue(harness.model.targetSelected)
        XCTAssertEqual(harness.model.target.latitude, 31.2304, accuracy: 1e-6)
        XCTAssertEqual(harness.model.target.longitude, 121.4737, accuracy: 1e-6)
        XCTAssertEqual(harness.model.target.altitude ?? 0, 18.5, accuracy: 0.1)
        XCTAssertTrue(harness.model.accessory.isLocationDesired)
        XCTAssertEqual(harness.driver.openCount, 1)
    }

    @MainActor
    func testStartCoordinateLocationConvertsGCJ02ToWGS84() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        let gcj = Gcj02.fromWgs(GeoPoint(31.2304, 121.4737))
        let intent = StartCoordinateLocationIntent(
            latitude: gcj.latitude,
            longitude: gcj.longitude,
            coordinateSystem: .gcj02
        )
        _ = try await intent.perform()

        XCTAssertEqual(harness.model.target.latitude, 31.2304, accuracy: 1e-4)
        XCTAssertEqual(harness.model.target.longitude, 121.4737, accuracy: 1e-4)
        XCTAssertTrue(harness.model.accessory.isLocationDesired)
    }

    @MainActor
    func testStartCoordinateLocationRejectsOutOfRangeCoordinates() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        let invalidIntents: [(StartCoordinateLocationIntent, LocationShortcutError)] = [
            (StartCoordinateLocationIntent(latitude: 90.1, longitude: 120), .invalidLatitude(90.1)),
            (StartCoordinateLocationIntent(latitude: -91.0, longitude: 120), .invalidLatitude(-91.0)),
            (StartCoordinateLocationIntent(latitude: .nan, longitude: 120), .invalidLatitude(.nan)),
            (StartCoordinateLocationIntent(latitude: 31.0, longitude: 180.5), .invalidLongitude(180.5)),
            (StartCoordinateLocationIntent(latitude: 31.0, longitude: -181.0), .invalidLongitude(-181.0)),
            (StartCoordinateLocationIntent(latitude: 31.0, longitude: .infinity), .invalidLongitude(.infinity)),
            (StartCoordinateLocationIntent(latitude: 31.0, longitude: 121.0, altitude: .nan), .invalidAltitude),
        ]

        for (intent, expected) in invalidIntents {
            do {
                _ = try await intent.perform()
                XCTFail("Expected error \(expected)")
            } catch let error as LocationShortcutError {
                XCTAssertEqual(error, expected)
                XCTAssertFalse(harness.model.accessory.isLocationDesired)
            } catch {
                XCTFail("Unexpected error type: \(error)")
            }
        }
    }

    @MainActor
    func testStartCoordinateLocationThrowsWhenEndpointUnavailable() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        harness.unavailableMessage = "测试端点不可用"
        let intent = StartCoordinateLocationIntent(latitude: 31.2304, longitude: 121.4737)
        do {
            _ = try await intent.perform()
            XCTFail("Expected startFailed error")
        } catch let error as LocationShortcutError {
            XCTAssertEqual(error, .startFailed("测试端点不可用"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - 2. StartFavoritePointLocationIntent & Query

    @MainActor
    func testFavoritePointEntityQueryFiltersPointsAndStartsSimulation() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        let savedPoint = harness.model.config.addFavorite(
            name: "东方明珠",
            latitude: 31.2397,
            longitude: 121.4998,
            altitude: 12.0,
            accuracy: 5.0
        )
        _ = harness.model.config.addFavorite(
            name: "外滩路线",
            latitude: 31.24,
            longitude: 121.49,
            altitude: nil,
            accuracy: nil,
            route: [RouteVertex(GeoPoint(31.24, 121.49)), RouteVertex(GeoPoint(31.25, 121.50))],
            pathSpeedMps: 5.0 / 3.6
        )

        let query = FavoritePointEntityQuery()
        let suggested = try await query.suggestedEntities()
        XCTAssertEqual(suggested.map(\.id), [savedPoint.id])
        XCTAssertEqual(suggested.first?.name, "东方明珠")

        let matched = try await query.entities(matching: "明珠")
        XCTAssertEqual(matched.map(\.id), [savedPoint.id])

        let byID = try await query.entities(for: [savedPoint.id, "missing"])
        XCTAssertEqual(byID.map(\.id), [savedPoint.id])

        let intent = StartFavoritePointLocationIntent(favoritePoint: try XCTUnwrap(suggested.first))
        _ = try await intent.perform()

        XCTAssertEqual(harness.model.draft.mode, .point)
        XCTAssertEqual(harness.model.targetName, "东方明珠")
        XCTAssertEqual(harness.model.target.latitude, 31.2397, accuracy: 1e-6)
        XCTAssertEqual(harness.model.target.longitude, 121.4998, accuracy: 1e-6)
        XCTAssertTrue(harness.model.accessory.isLocationDesired)
    }

    @MainActor
    func testStartFavoritePointThrowsWhenDeleted() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        let staleEntity = FavoritePointEntity(id: "deleted-id", name: "已删除收藏点", latitude: 31.0, longitude: 121.0)
        let intent = StartFavoritePointLocationIntent(favoritePoint: staleEntity)
        do {
            _ = try await intent.perform()
            XCTFail("Expected favoritePointNotFound")
        } catch let error as LocationShortcutError {
            XCTAssertEqual(error, .favoritePointNotFound("已删除收藏点"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - 3. StartFavoriteRouteLocationIntent & Query

    @MainActor
    func testFavoriteRouteEntityQueryFiltersRoutesAndSwitchesBetweenModes() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        let savedPoint = harness.model.config.addFavorite(
            name: "公司",
            latitude: 31.23,
            longitude: 121.47,
            altitude: nil,
            accuracy: nil
        )
        let savedRoute = harness.model.config.addFavorite(
            name: "晨跑路线",
            latitude: 31.23,
            longitude: 121.47,
            altitude: nil,
            accuracy: nil,
            route: [
                RouteVertex(GeoPoint(31.23, 121.47)),
                RouteVertex(GeoPoint(31.235, 121.475)),
                RouteVertex(GeoPoint(31.24, 121.48)),
            ],
            pathSpeedMps: 10.0 / 3.6,
            pathLoop: false,
            pathSpeedProfile: PathSpeedProfile.walking.rawValue
        )

        let query = FavoriteRouteEntityQuery()
        let suggested = try await query.suggestedEntities()
        XCTAssertEqual(suggested.map(\.id), [savedRoute.id])
        XCTAssertEqual(suggested.first?.pointCount, 3)

        let matched = try await query.entities(matching: "晨跑")
        XCTAssertEqual(matched.map(\.id), [savedRoute.id])

        // Start a point session first to verify switching from active point to route works cleanly.
        _ = try await StartCoordinateLocationIntent(latitude: 31.2, longitude: 121.4).perform()
        XCTAssertTrue(harness.model.accessory.isLocationDesired)

        let routeIntent = StartFavoriteRouteLocationIntent(
            favoriteRoute: try XCTUnwrap(suggested.first),
            speedKmh: 18.0
        )
        _ = try await routeIntent.perform()

        XCTAssertEqual(harness.model.draft.mode, .path)
        XCTAssertEqual(harness.model.targetName, "晨跑路线")
        XCTAssertEqual(harness.model.route.count, 3)
        XCTAssertEqual(Double(harness.model.draft.pathSpeedKmh) ?? 0, 18.0, accuracy: 0.1)
        XCTAssertTrue(harness.model.accessory.isLocationDesired)
        XCTAssertGreaterThanOrEqual(harness.driver.closeCount, 1)

        // Switching back from an active route session to a favorite point stops route lock cleanly.
        _ = try await StartFavoritePointLocationIntent(favoritePoint: FavoritePointEntity(favorite: savedPoint)).perform()
        XCTAssertEqual(harness.model.draft.mode, .point)
        XCTAssertEqual(harness.model.targetName, "公司")
        XCTAssertTrue(harness.model.accessory.isLocationDesired)
    }

    @MainActor
    func testStartFavoriteRouteThrowsForDeletedEmptyOrInsufficientRoute() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        let missing = FavoriteRouteEntity(id: "no-such-route", name: "未知路线", pointCount: 2)
        do {
            _ = try await StartFavoriteRouteLocationIntent(favoriteRoute: missing).perform()
            XCTFail("Expected favoriteRouteNotFound")
        } catch let error as LocationShortcutError {
            XCTAssertEqual(error, .favoriteRouteNotFound("未知路线"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let emptyRoute = harness.model.config.addFavorite(
            name: "空路径",
            latitude: 31.23,
            longitude: 121.47,
            altitude: nil,
            accuracy: nil,
            route: []
        )
        do {
            _ = try await StartFavoriteRouteLocationIntent(favoriteRoute: FavoriteRouteEntity(favorite: emptyRoute)).perform()
            XCTFail("Expected favoriteRouteEmpty")
        } catch let error as LocationShortcutError {
            XCTAssertEqual(error, .favoriteRouteEmpty("空路径"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let singlePointRoute = harness.model.config.addFavorite(
            name: "单点路径",
            latitude: 31.23,
            longitude: 121.47,
            altitude: nil,
            accuracy: nil,
            route: [RouteVertex(GeoPoint(31.23, 121.47))]
        )
        do {
            _ = try await StartFavoriteRouteLocationIntent(favoriteRoute: FavoriteRouteEntity(favorite: singlePointRoute)).perform()
            XCTFail("Expected favoriteRouteInsufficientPoints")
        } catch let error as LocationShortcutError {
            XCTAssertEqual(error, .favoriteRouteInsufficientPoints("单点路径"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await StartFavoriteRouteLocationIntent(favoriteRoute: missing, speedKmh: -5).perform()
            XCTFail("Expected invalidSpeed")
        } catch let error as LocationShortcutError {
            XCTAssertEqual(error, .invalidSpeed(-5))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - 4. StopLocationIntent

    @MainActor
    func testStopLocationTerminatesActiveSessionAndCleansState() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        _ = try await StartCoordinateLocationIntent(latitude: 31.2304, longitude: 121.4737).perform()
        harness.makeRunningSession()
        XCTAssertEqual(harness.model.locationState, .running)

        _ = try await StopLocationIntent().perform()
        XCTAssertEqual(harness.model.locationState, .idle)
        XCTAssertFalse(harness.model.accessory.isLocationDesired)
        XCTAssertGreaterThanOrEqual(harness.driver.closeCount, 1)

        // Calling stop again while idle remains idempotent.
        _ = try await StopLocationIntent().perform()
        XCTAssertEqual(harness.model.locationState, .idle)
    }

    // MARK: - 5. RefreshLocationCacheIntent

    @MainActor
    func testRefreshLocationCacheRequiresRunningSessionAndTriggersWorkflow() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        LocationShortcutRuntime.waitForRefreshWindow = { _ in true }
        LocationShortcutRuntime.waitForRunningSession = { model in model.hasRunningSession }

        do {
            _ = try await RefreshLocationCacheIntent().perform()
            XCTFail("Expected locationNotRunning when idle")
        } catch let error as LocationShortcutError {
            XCTAssertEqual(error, .locationNotRunning)
        }

        _ = try await StartCoordinateLocationIntent(latitude: 31.2304, longitude: 121.4737).perform()
        harness.makeRunningSession()
        XCTAssertTrue(harness.model.hasRunningSession)

        var triggered = false
        LocationShortcutRuntime.triggerLocationRefresh = { _ in
            triggered = true
            return .active(diagnostic: nil)
        }

        _ = try await RefreshLocationCacheIntent().perform()
        XCTAssertTrue(triggered)
    }

    @MainActor
    func testRefreshLocationCacheThrowsWhenForegroundWindowUnavailable() async throws {
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        LocationShortcutRuntime.waitForRefreshWindow = { _ in false }
        do {
            _ = try await RefreshLocationCacheIntent().perform()
            XCTFail("Expected refreshWindowUnavailable")
        } catch let error as LocationShortcutError {
            XCTAssertEqual(error, .refreshWindowUnavailable)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - AppShortcutsProvider Registration & Optional Foreground Toggle

    func testAllFiveShortcutsAreRegisteredAndDefaultToBackgroundStart() throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        XCTAssertEqual(Iap2LocShortcutsProvider.appShortcuts.count, 5)
        XCTAssertFalse(StartCoordinateLocationIntent.openAppWhenRun)
        XCTAssertFalse(StartFavoritePointLocationIntent.openAppWhenRun)
        XCTAssertFalse(StartFavoriteRouteLocationIntent.openAppWhenRun)
        XCTAssertFalse(StopLocationIntent.openAppWhenRun)
        XCTAssertTrue(RefreshLocationCacheIntent.openAppWhenRun)
    }

    @MainActor
    func testStartIntentsOnlyOpenAppWhenOptionalParameterIsEnabled() async throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires iOS 16.4+") }
        let harness = try ShortcutTestHarness()
        defer { harness.tearDown() }

        var foregroundRequests = 0
        LocationShortcutRuntime.openAppInForeground = { _, _ in
            foregroundRequests += 1
        }

        let point = harness.model.config.addFavorite(name: "测试点", latitude: 31.24, longitude: 121.48, altitude: nil, accuracy: nil)
        let route = harness.model.config.addFavorite(
            name: "测试路径",
            latitude: 31.24,
            longitude: 121.48,
            altitude: nil,
            accuracy: nil,
            route: [RouteVertex(GeoPoint(31.24, 121.48)), RouteVertex(GeoPoint(31.25, 121.49))]
        )

        // Default (openApp = false) stays in background and never requests foreground.
        _ = try await StartCoordinateLocationIntent(latitude: 31.2304, longitude: 121.4737).perform()
        _ = try await StartFavoritePointLocationIntent(favoritePoint: FavoritePointEntity(favorite: point)).perform()
        _ = try await StartFavoriteRouteLocationIntent(favoriteRoute: FavoriteRouteEntity(favorite: route)).perform()
        XCTAssertEqual(foregroundRequests, 0)

        // Enabling openApp = true requests foreground on all three start intents.
        _ = try await StartCoordinateLocationIntent(latitude: 31.2304, longitude: 121.4737, openApp: true).perform()
        XCTAssertEqual(foregroundRequests, 1)

        _ = try await StartFavoritePointLocationIntent(favoritePoint: FavoritePointEntity(favorite: point), openApp: true).perform()
        XCTAssertEqual(foregroundRequests, 2)

        _ = try await StartFavoriteRouteLocationIntent(favoriteRoute: FavoriteRouteEntity(favorite: route), openApp: true).perform()
        XCTAssertEqual(foregroundRequests, 3)

        // Even if foreground escalation throws (e.g. locked screen), location remains started.
        LocationShortcutRuntime.openAppInForeground = { _, _ in
            throw NSError(domain: "test", code: 1)
        }
        _ = try await StartCoordinateLocationIntent(latitude: 31.2304, longitude: 121.4737, openApp: true).perform()
        XCTAssertTrue(harness.model.accessory.isLocationDesired)
    }
}

@MainActor
private final class ShortcutTestHarness {
    let tempDirectory: URL
    let defaultsSuite: String
    let defaults: UserDefaults
    let driver: StubAccessoryDriver
    let coordinator: AccessoryCoordinator
    let model: AppModel
    var unavailableMessage: String?

    private let savedModelProvider: () -> AppModel
    private let savedWaitForRefreshWindow: (AppModel) async -> Bool
    private let savedWaitForForegroundForLiveActivity: (AppModel) async -> Bool
    private let savedOpenAppInForeground: (@MainActor () async throws -> Void, AppModel) async throws -> Void
    private let savedWaitForRunningSession: (AppModel) async -> Bool
    private let savedTriggerLocationRefresh: (AppModel) async -> LocationRefreshOutcome

    init() throws {
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("iap2loc.shortcuts." + UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defaultsSuite = "iap2loc.shortcuts.tests." + UUID().uuidString
        guard let suiteDefaults = UserDefaults(suiteName: defaultsSuite) else {
            throw NSError(domain: "LocationShortcutsTests", code: 1)
        }
        defaults = suiteDefaults
        let settings = AppSettings(store: defaults)
        settings.liveActivities = false
        driver = StubAccessoryDriver()
        var unavailableBox: (() -> String?) = { nil }
        coordinator = AccessoryCoordinator(
            driver: driver,
            unavailableReason: { unavailableBox() },
            startReporting: {},
            stopReporting: {}
        )
        model = AppModel(
            documentsDirectory: tempDirectory,
            appSettings: settings,
            startServices: false,
            accessoryCoordinator: coordinator
        )

        savedModelProvider = LocationShortcutRuntime.modelProvider
        savedWaitForRefreshWindow = LocationShortcutRuntime.waitForRefreshWindow
        savedWaitForForegroundForLiveActivity = LocationShortcutRuntime.waitForForegroundForLiveActivity
        savedOpenAppInForeground = LocationShortcutRuntime.openAppInForeground
        savedWaitForRunningSession = LocationShortcutRuntime.waitForRunningSession
        savedTriggerLocationRefresh = LocationShortcutRuntime.triggerLocationRefresh

        unavailableBox = { [weak self] in self?.unavailableMessage }
        LocationShortcutRuntime.modelProvider = { [unowned self] in self.model }
        LocationShortcutRuntime.waitForForegroundForLiveActivity = { _ in true }
        LocationShortcutRuntime.openAppInForeground = { _, _ in }
    }

    func makeRunningSession() {
        let session = SessionSnapshot(
            id: "shortcut-test",
            label: "test",
            stage: .streaming,
            link: "Normal",
            sent: 1,
            error: nil,
            hasIdentity: true,
            identification: .accepted,
            authenticationFailed: false,
            subscribed: true,
            authenticated: true
        )
        driver.snapshots = [session]
        model.sessions = [session]
        coordinator.refresh(snapshots: [session])
    }

    func tearDown() {
        LocationShortcutRuntime.modelProvider = savedModelProvider
        LocationShortcutRuntime.waitForRefreshWindow = savedWaitForRefreshWindow
        LocationShortcutRuntime.waitForForegroundForLiveActivity = savedWaitForForegroundForLiveActivity
        LocationShortcutRuntime.openAppInForeground = savedOpenAppInForeground
        LocationShortcutRuntime.waitForRunningSession = savedWaitForRunningSession
        LocationShortcutRuntime.triggerLocationRefresh = savedTriggerLocationRefresh
        defaults.removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: tempDirectory)
    }
}

private final class StubAccessoryDriver: AccessorySessionManaging {
    var snapshots: [SessionSnapshot] = []
    private(set) var openCount = 0
    private(set) var closeCount = 0

    func open(rate: Int, completion: @escaping () -> Void) {
        openCount += 1
        completion()
    }

    func close(completion: @escaping () -> Void) {
        closeCount += 1
        snapshots = []
        completion()
    }
}

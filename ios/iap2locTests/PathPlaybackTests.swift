import XCTest
import MapKit
@testable import iap2loc

final class PathPlaybackTests: XCTestCase {
    func testPathWaitsForActivationAndPausesWithoutElapsedCatchup() {
        var now: Int64 = 0
        let target = LocationTarget(latitude: 0, longitude: 0, clock: { now })
        target.apply(TargetUpdate(mode: .path, route: [RouteVertex(GeoPoint(0, 0)), RouteVertex(GeoPoint(0, 0.01))],
                                  pathSpeedMps: 10, pathLoop: false))
        now = 30_000
        XCTAssertEqual(target.snapshot().pathTravelledMeters, 0)
        XCTAssertEqual(target.next().speedMetersPerSecond, 0)
        target.setPathActive(true)
        now += 10_000
        XCTAssertEqual(target.snapshot().pathTravelledMeters, 100, accuracy: 0.01)
        target.setPathActive(false)
        now += 100_000
        XCTAssertEqual(target.snapshot().pathTravelledMeters, 100, accuracy: 0.01)
        target.setPathActive(true)
        now += 5_000
        XCTAssertEqual(target.snapshot().pathTravelledMeters, 150, accuracy: 0.01)
        now += 1_000_000
        XCTAssertEqual(target.next().longitude, 0.01, accuracy: 1e-8)
        XCTAssertEqual(target.next().speedMetersPerSecond, 0)
    }

    func testSpeedJitterIsBoundedAndMovementUsesTheSameSpeed() {
        var now: Int64 = 0
        var value = 0.0
        let target = LocationTarget(latitude: 0, longitude: 0, clock: { now }, random: { value })
        target.apply(TargetUpdate(mode: .path, route: [RouteVertex(GeoPoint(0, 0)), RouteVertex(GeoPoint(0, 1))],
                                  pathSpeedMps: 10, pathSpeedJitterMps: 2))
        target.setPathActive(true)
        XCTAssertEqual(target.next().speedMetersPerSecond, 8)
        now = 1000
        value = 1
        XCTAssertEqual(target.next().speedMetersPerSecond, 12)
        XCTAssertEqual(target.snapshot().pathTravelledMeters, 8, accuracy: 0.01)
        now = 1500
        XCTAssertEqual(target.snapshot().pathTravelledMeters, 14, accuracy: 0.01)
        target.apply(TargetUpdate(pathSpeedJitterMps: 0))
        XCTAssertEqual(target.next().speedMetersPerSecond, 10)
        XCTAssertEqual(target.snapshot().pathTravelledMeters, 14, accuracy: 0.01)
    }

    func testZeroAndFiveHundredKphAreNotClampedToTheOldLimits() {
        let target = LocationTarget(latitude: 0, longitude: 0)
        target.apply(TargetUpdate(pathSpeedMps: 500 / 3.6))
        XCTAssertEqual(target.snapshot().pathSpeedMps, 500 / 3.6, accuracy: 1e-9)
        target.apply(TargetUpdate(pathSpeedMps: 0))
        XCTAssertEqual(target.snapshot().pathSpeedMps, 0)
        XCTAssertEqual(PathSpeedProfile.walking.range, 0...20)
        XCTAssertEqual(PathSpeedProfile.driving.range, 5...200)
        XCTAssertEqual(PathSpeedProfile.custom.range, 0...500)
    }

    func testRealismSlowsAtRightAnglesAndRecoversWithoutMovingOnToggle() {
        let vertices = [RouteVertex(GeoPoint(0, 0)), RouteVertex(GeoPoint(0, 0.001)), RouteVertex(GeoPoint(0.001, 0.001))]
        let path = RoutePath(vertices)
        let corner = path.lengthMeters / 2
        XCTAssertEqual(path.turnSpeedScale(at: 0, speed: 10), 1)
        XCTAssertLessThan(path.turnSpeedScale(at: corner, speed: 10), 0.5)
        XCTAssertEqual(path.turnSpeedScale(at: corner + 30, speed: 10), 1)
        let target = LocationTarget(latitude: 0, longitude: 0, clock: { 0 })
        target.apply(TargetUpdate(mode: .path, route: vertices, pathSpeedMps: 10, pathRealism: true))
        target.seekPath(to: 0.5)
        target.setPathActive(true)
        let slow = target.next()
        XCTAssertLessThan(slow.speedMetersPerSecond ?? 10, 5)
        target.apply(TargetUpdate(pathRealism: false))
        let normal = target.next()
        XCTAssertEqual(normal.speedMetersPerSecond, 10)
        XCTAssertEqual(normal.longitude, slow.longitude)
        XCTAssertEqual(normal.latitude, slow.latitude)
    }

    func testRealismAlsoSlowsWhenSamplesAreFiveSecondsApart() {
        var sparseClock: Int64 = 0
        var frequentClock: Int64 = 0
        let sparse = LocationTarget(latitude: 0, longitude: 0, clock: { sparseClock })
        let frequent = LocationTarget(latitude: 0, longitude: 0, clock: { frequentClock })
        let update = TargetUpdate(mode: .path,
            route: [RouteVertex(GeoPoint(0, 0)), RouteVertex(GeoPoint(0, 0.001)), RouteVertex(GeoPoint(0.001, 0.001))],
            pathSpeedMps: 10, pathLoop: false, pathRealism: true)
        sparse.apply(update); frequent.apply(update)
        sparse.setPathActive(true); frequent.setPathActive(true)
        for step in 1...100 {
            frequentClock = Int64(step * 200)
            _ = frequent.snapshot()
            if step % 25 == 0 { sparseClock = frequentClock; _ = sparse.snapshot() }
        }
        XCTAssertEqual(sparse.snapshot().pathTravelledMeters, frequent.snapshot().pathTravelledMeters, accuracy: 0.05)
        XCTAssertLessThan(sparse.snapshot().pathTravelledMeters, 200)
    }

    func testSeekingTimedRouteUsesDistanceAndCanHoldTheLoopEndpoint() {
        var now: Int64 = 0
        let target = LocationTarget(latitude: 0, longitude: 0, clock: { now })
        target.apply(TargetUpdate(mode: .path, route: [RouteVertex(GeoPoint(0, 0), 0),
            RouteVertex(GeoPoint(0, 0.001), 10), RouteVertex(GeoPoint(0, 0.002), 100)]))
        target.seekPath(to: 0.5)
        XCTAssertEqual(target.next().longitude, 0.001, accuracy: 1e-8)
        now = 20_000
        XCTAssertEqual(target.next().longitude, 0.001, accuracy: 1e-8)
        target.seekPath(to: 1)
        XCTAssertEqual(target.next().longitude, 0.002, accuracy: 1e-8)
        target.setPathActive(true)
        now += 1000
        XCTAssertLessThan(target.next().longitude, 0.001)
    }

    func testTimedGPXAlsoWaitsAndPauses() {
        var now: Int64 = 0
        let target = LocationTarget(latitude: 0, longitude: 0, clock: { now })
        target.apply(TargetUpdate(mode: .path,
            route: [RouteVertex(GeoPoint(0, 0), 100), RouteVertex(GeoPoint(0, 0.01), 200)], pathLoop: false))
        now = 30_000
        XCTAssertEqual(target.next().longitude, 0)
        target.setPathActive(true)
        now += 50_000
        XCTAssertEqual(target.next().longitude, 0.005, accuracy: 1e-7)
        target.setPathActive(false)
        now += 100_000
        XCTAssertEqual(target.next().longitude, 0.005, accuracy: 1e-7)
        XCTAssertEqual(target.next().speedMetersPerSecond, 0)
    }
}

@MainActor
final class ConsoleStateTests: XCTestCase {
    func testRoadPlanUsesOnlyEndpointsAndRejectsZeroLengthLoop() {
        let points = [GeoPoint(31, 121), GeoPoint(31.001, 121.002), GeoPoint(31.003, 121.001), GeoPoint(31, 121)]
        let plan = RoadRoutePlan(points: points, profile: .walking, speedKmh: 5)
        XCTAssertEqual(plan.waypoints, [points[0]])
        XCTAssertEqual(plan.transportType, .walking)
        let repeated = RoadRoutePlan(points: [points[0], points[0], points[1], points[2]], profile: .driving, speedKmh: 60)
        XCTAssertEqual(repeated.waypoints, [points[0], points[2]])
        XCTAssertEqual(repeated.transportType, .automobile)
    }

    func testRoadPlanUsesDrivingBeyondTwoKilometersRegardlessOfSpeedProfile() {
        let origin = GeoPoint(0, 0)
        for profile in [PathSpeedProfile.walking, .custom] {
            let near = RoadRoutePlan(points: [origin, GeoPoint(0, 0.0179)], profile: profile, speedKmh: 5)
            let far = RoadRoutePlan(points: [origin, GeoPoint(0, 0.0181)], profile: profile, speedKmh: 5)
            XCTAssertEqual(near.transportType, .walking)
            XCTAssertEqual(far.transportType, .automobile)
        }
    }

    func testArrivalEstimateFollowsSpeedProgressPauseAndGPXTiming() throws {
        try withModel { model in
            model.addRoutePoint(latitude: 0, longitude: 0)
            model.addRoutePoint(latitude: 0, longitude: 0.001)
            model.addRoutePoint(latitude: 0, longitude: 0.002)
            model.setQuickParameter(\.pathSpeedKmh, value: 5)
            model.seekRouteProgress(0.5)
            XCTAssertEqual(try XCTUnwrap(model.pathRemainingSeconds), model.target.routeLengthMeters * 0.5 / (5 / 3.6), accuracy: 0.01)
            model.togglePathMovement()
        XCTAssertEqual(model.pathArrivalText, L10n.text("已暂停"))
            model.togglePathMovement()
            model.setQuickParameter(\.pathSpeedKmh, value: 0)
            XCTAssertNil(model.pathRemainingSeconds)
            model.route[0].timeSeconds = 0
            model.route[1].timeSeconds = 10
            model.route[2].timeSeconds = 110
            model.routeDirty = true
            model.applyDraft(quiet: true)
            model.seekRouteProgress(0.25)
            XCTAssertTrue(model.target.pathTimed)
            XCTAssertEqual(try XCTUnwrap(model.pathRemainingSeconds), 105, accuracy: 0.01)
        }
    }

    private func withModel(coordinator: AccessoryCoordinator? = nil, _ body: (AppModel) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "iap2loc-tests-" + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: directory); store.removePersistentDomain(forName: suite) }
        let model = AppModel(documentsDirectory: directory, appSettings: AppSettings(store: store), startServices: false, accessoryCoordinator: coordinator)
        try body(model)
    }

    private final class PathDriver: AccessorySessionManaging {
        var snapshots: [SessionSnapshot] = []
        var deferClose = false
        var closeCount = 0
        var completion: (() -> Void)?
        func open(rate: Int, completion: @escaping () -> Void) { completion() }
        func close(completion: @escaping () -> Void) {
            closeCount += 1
            if deferClose { self.completion = completion } else { completion() }
        }
    }

    func testEmptyModeChangesDoNotStopAnIdleAccessoryOrFlashStoppingState() throws {
        let driver = PathDriver()
        let coordinator = AccessoryCoordinator(driver: driver, unavailableReason: { nil }, startReporting: {}, stopReporting: {})
        try withModel(coordinator: coordinator) { model in
            let original = driver.closeCount
            for _ in 0..<4 {
                model.setMode(.path)
                XCTAssertEqual(model.locationState, .idle)
                XCTAssertFalse(model.targetSelected)
                model.setMode(.point)
                XCTAssertEqual(model.locationState, .idle)
                XCTAssertFalse(model.targetSelected)
            }
            XCTAssertEqual(driver.closeCount, original)
        }
    }

    func testRequestedPathSessionLocksEveryGeometryEntryUntilTeardownFinishes() throws {
        let driver = PathDriver()
        let coordinator = AccessoryCoordinator(driver: driver, unavailableReason: { nil },
            startReporting: {}, stopReporting: {})
        try withModel(coordinator: coordinator) { model in
            model.addRoutePoint(latitude: 31, longitude: 121)
            model.addRoutePoint(latitude: 31.01, longitude: 121.01)
            model.addRoutePoint(latitude: 31.02, longitude: 121.02)
            let vertices = model.route
            model.seekRouteProgress(0.4)
            let distance = model.target.pathTravelledMeters
            model.startLocation()
            XCTAssertTrue(model.routeEditingLocked, "lock starts before the first streaming packet")
            @MainActor func attemptEdits() {
                model.addRoutePoint(fromMap: 32, longitude: 122)
                model.addDrawnRoute([.init(latitude: 32, longitude: 122), .init(latitude: 33, longitude: 123)])
                model.removeRoutePoint(at: 0)
                model.clearRoute()
                model.clearTarget()
                model.undoRoutePoint()
                model.importGPX(URL(fileURLWithPath: "/not-a-real-track.gpx"))
                model.fitRouteToRoads()
                model.applyRoadRoute([RouteVertex(GeoPoint(32, 122)), RouteVertex(GeoPoint(33, 123))])
                model.setMode(.point)
                model.setPoint(fromMap: 32, longitude: 122)
                model.useDeviceLocation()
                model.usePlace(Place(name: "Destination", address: "", latitude: 32, longitude: 122))
                model.routeFromCurrentLocation(to: Place(name: "Destination", address: "", latitude: 32, longitude: 122))
                XCTAssertFalse(model.closeRoute())
        XCTAssertEqual(model.toast, L10n.text("请停止定位后再修改路径"))
                XCTAssertEqual(model.route, vertices)
                XCTAssertEqual(model.draft.mode, .path)
                XCTAssertEqual(model.target.pathTravelledMeters, distance, accuracy: 0.01)
            }
            attemptEdits()
            coordinator.refresh(snapshots: [SessionSnapshot(id: "unit", label: "unit", stage: .streaming,
                link: "Normal", sent: 1, error: nil, hasIdentity: true, identification: .accepted,
                authenticationFailed: false, subscribed: true, authenticated: true)])
            XCTAssertEqual(model.locationState, .running)
            model.togglePathMovement()
            attemptEdits()
            model.setQuickParameter(\.pathSpeedKmh, value: 8)
            model.beginRouteSeek(); model.seekRouteProgress(0.4); model.endRouteSeek()
            XCTAssertTrue(model.pathMovementPaused)
            driver.deferClose = true
            model.stopLocation()
            XCTAssertTrue(model.routeEditingLocked, "teardown must complete before geometry unlocks")
            attemptEdits()
            driver.completion?()
            XCTAssertFalse(model.routeEditingLocked)
            model.clearRoute()
            XCTAssertTrue(model.route.isEmpty)
        }
    }

    func testPointSessionLocksOnlyModeSwitchingUntilStopped() throws {
        let driver = PathDriver()
        let coordinator = AccessoryCoordinator(driver: driver, unavailableReason: { nil },
            startReporting: {}, stopReporting: {})
        try withModel(coordinator: coordinator) { model in
            model.setPoint(latitude: 31, longitude: 121)
            XCTAssertFalse(model.modeSwitchLocked)
            model.startLocation()
            XCTAssertTrue(model.modeSwitchLocked)
            XCTAssertFalse(model.routeEditingLocked)
            model.setMode(.path)
            XCTAssertEqual(model.draft.mode, .point)
            var edited = model.draft
            edited.mode = .path
            model.applyParameterDraft(edited)
            XCTAssertEqual(model.draft.mode, .point)
            // Point editing and parameter updates retain their existing behavior.
            model.setPoint(fromMap: 32, longitude: 122)
            model.setQuickParameter(\.altitude, value: 12)
            model.setQuickParameter(\.jitter, value: 20)
            XCTAssertEqual(model.target.latitude, 32)
            XCTAssertEqual(model.target.altitude, 12)
            XCTAssertEqual(model.target.jitterMeters, 20)
            driver.deferClose = true
            model.stopLocation()
            XCTAssertTrue(model.modeSwitchLocked)
            XCTAssertFalse(model.routeEditingLocked)
            model.setMode(.path)
            XCTAssertEqual(model.draft.mode, .point)
            driver.completion?()
            XCTAssertFalse(model.modeSwitchLocked)
            model.setMode(.path)
            XCTAssertEqual(model.draft.mode, .path)
            model.setMode(.point)
            XCTAssertEqual(model.draft.mode, .point)
        }
    }

    func testSearchRouteCommitKeepsThePointSelectionAndSupportsWholeOperationUndo() throws {
        try withModel { model in
            model.setPoint(latitude: 31, longitude: 121, name: "Original point")
            let vertices = [RouteVertex(GeoPoint(32, 122)), RouteVertex(GeoPoint(32.01, 122.01))]
            model.applyRoadRoute(vertices, destinationName: "Search destination")
            XCTAssertEqual(model.draft.mode, .path)
            XCTAssertEqual(model.route, vertices)
            XCTAssertEqual(model.targetName, "Search destination")
            XCTAssertFalse(model.accessory.isLocationDesired)
            model.undoRoutePoint()
            XCTAssertTrue(model.route.isEmpty)
            model.setMode(.point)
            XCTAssertTrue(model.targetSelected)
            XCTAssertEqual(model.targetName, "Original point")
            XCTAssertEqual(model.target.latitude, 31)
        }
    }

    func testQuickAccuracyEntersAutomaticWithoutAnExtraDecimalStep() throws {
        try withModel { model in
            model.setQuickParameter(\.accuracy, value: 0.1)
            model.adjustQuickValue(\.accuracy, increase: true)
            XCTAssertEqual(model.draft.accuracy, "1.0")
            model.adjustQuickValue(\.accuracy, increase: false)
            XCTAssertTrue(model.accuracyIsAutomatic)
            XCTAssertNil(model.target.resolvedAccuracy)
            model.adjustQuickValue(\.accuracy, increase: true)
            XCTAssertEqual(model.draft.accuracy, "1.0")
            model.adjustQuickValue(\.accuracy, increase: true)
            XCTAssertEqual(model.draft.accuracy, "2.0")
            model.adjustQuickValue(\.accuracy, increase: false)
            XCTAssertEqual(model.draft.accuracy, "1.0")
            XCTAssertFalse(model.targetSelected)
        }
    }

    func testManualAltitudeStillSupportsValuesBelowSeaLevel() throws {
        try withModel { model in
            model.setQuickParameter(\.altitude, value: -1)
            model.adjustQuickValue(\.altitude, increase: false)
            XCTAssertEqual(model.draft.altitude, "-2.0")
            model.adjustQuickValue(\.altitude, increase: true)
            XCTAssertEqual(model.target.resolvedAltitude, -1)
        }
    }

    func testStartsUnselectedAndClearedRouteIsNotReused() throws {
        try withModel { model in
            XCTAssertFalse(model.targetSelected)
            model.setMode(.path)
            model.addRoutePoint(latitude: 31, longitude: 121)
            model.addRoutePoint(latitude: 31.01, longitude: 121.01)
            XCTAssertEqual(model.target.pathTravelledMeters, 0)
            model.clearTarget()
            XCTAssertTrue(model.route.isEmpty)
            XCTAssertFalse(model.targetSelected)
            model.addRoutePoint(latitude: 32, longitude: 122)
            XCTAssertEqual(model.route.map(\.point), [GeoPoint(32, 122)])
            model.undoRoutePoint()
            XCTAssertFalse(model.targetSelected)
        }
    }

    func testClosingRouteUsesExactStartAndUndoKeepsOtherVertices() throws {
        try withModel { model in
            for point in [GeoPoint(31, 121), GeoPoint(31, 121.01), GeoPoint(31.01, 121.01)] {
                model.addRoutePoint(latitude: point.latitude, longitude: point.longitude)
            }
            model.closeRoute()
            XCTAssertEqual(model.route.count, 4)
            XCTAssertEqual(model.route.first, model.route.last)
            model.undoRoutePoint()
            XCTAssertEqual(model.route.count, 3)
            XCTAssertNotEqual(model.route.first, model.route.last)
        }
    }

    func testBothModesRemainEditableAndKeepTheirOwnSelection() throws {
        try withModel { model in
            model.setQuickParameter(\.altitude, value: 12)
            XCTAssertFalse(model.targetSelected)
            model.setMode(.path)
            model.addRoutePoint(latitude: 31, longitude: 121)
            model.addRoutePoint(latitude: 31.01, longitude: 121.01)
            let previousRoute = model.route
            model.setMode(.point)
            XCTAssertFalse(model.targetSelected)
            model.setPoint(fromMap: 32, longitude: 122)
            XCTAssertTrue(model.targetSelected)
            model.setMode(.path)
            XCTAssertEqual(model.route, previousRoute)
            model.addRoutePoint(fromMap: 31.02, longitude: 121.02)
            XCTAssertEqual(model.route.count, 3)
            model.setMode(.point)
            XCTAssertFalse(model.closeRoute(), "a stale map callback must not switch a point editor back to path")
            model.setPoint(fromMap: 33, longitude: 123)
            XCTAssertEqual(model.target.latitude, 33)
            XCTAssertEqual(model.draft.mode, .point)
        }
    }

    func testDrawnRouteAndFavoriteRoundTripPreserveEveryVertexAndTiming() throws {
        try withModel { model in
            model.setMode(.path)
            model.addDrawnRoute([.init(latitude: 31, longitude: 121), .init(latitude: 31.01, longitude: 121.02)])
            model.route[0].timeSeconds = 10
            model.route[1].timeSeconds = 20
            model.routeDirty = true
            model.applyDraft(quiet: true)
            model.setQuickFlag(\.pathRealism, value: true)
            model.addFavorite(name: "完整轨迹")
            let favorite = try XCTUnwrap(model.currentFavorite)
            XCTAssertEqual(favorite.route, model.route)
            let bytes = try model.config.exportData()
            model.clearRoute()
            try model.config.importData(bytes)
            model.configurationDidChange()
            model.useFavorite(try XCTUnwrap(model.favorites.first))
            XCTAssertEqual(model.draft.mode, .path)
            XCTAssertEqual(model.route, favorite.route)
            XCTAssertTrue(model.target.pathTimed)
            XCTAssertTrue(model.draft.pathRealism)
            XCTAssertEqual(model.currentFavorite?.id, favorite.id)
        }
    }

    func testManualPathPauseDoesNotRequestAnAccessoryStop() throws {
        try withModel { model in
            model.setMode(.path)
            model.addRoutePoint(latitude: 31, longitude: 121)
            model.addRoutePoint(latitude: 31.01, longitude: 121.01)
            let before = model.locationState
            model.togglePathMovement()
            XCTAssertTrue(model.pathMovementPaused)
            XCTAssertFalse(model.shouldAdvancePath)
            XCTAssertEqual(model.locationState, before)
            model.togglePathMovement()
            XCTAssertFalse(model.pathMovementPaused)
            XCTAssertFalse(model.shouldAdvancePath, "resuming must still wait for an active effective location")
        }
    }

    func testSeekingRetainsManualPauseAndDoesNotRestartLocation() throws {
        try withModel { model in
            model.addRoutePoint(latitude: 0, longitude: 0)
            model.addRoutePoint(latitude: 0, longitude: 0.01)
            model.togglePathMovement()
            let before = model.locationState
            model.beginRouteSeek()
            model.seekRouteProgress(0.5)
            model.endRouteSeek()
            XCTAssertTrue(model.pathMovementPaused)
            XCTAssertFalse(model.pathSeeking)
            XCTAssertEqual(model.locationState, before)
            XCTAssertEqual(model.target.pathTravelledMeters, model.target.routeLengthMeters / 2, accuracy: 0.01)
        }
    }

    func testUndoRestoresWholeDrawingClearAndRoadOperations() throws {
        try withModel { model in
            model.addRoutePoint(latitude: 31, longitude: 121)
            model.addRoutePoint(latitude: 31.01, longitude: 121.01)
            let original = model.route
            model.addDrawnRoute([.init(latitude: 31.02, longitude: 121.02), .init(latitude: 31.03, longitude: 121.03)])
            model.undoRoutePoint()
            XCTAssertEqual(model.route, original, "one undo removes the whole stroke")
            model.applyRoadRoute([RouteVertex(GeoPoint(31, 121)), RouteVertex(GeoPoint(31.005, 121.006)), RouteVertex(GeoPoint(31.01, 121.01))])
            model.undoRoutePoint()
            XCTAssertEqual(model.route, original, "one undo restores the unsnapped route")
            model.clearRoute()
            XCTAssertTrue(model.route.isEmpty)
            model.undoRoutePoint()
            XCTAssertEqual(model.route, original)
            XCTAssertFalse(model.accessory.isLocationDesired, "undo must not restart the stopped accessory")
        }
    }

    func testUndoRestoresTheRouteBeforeGPXImport() throws {
        try withModel { model in
            model.addRoutePoint(latitude: 31, longitude: 121)
            model.addRoutePoint(latitude: 31.01, longitude: 121.01)
            let original = model.route
            let url = model.config.file.deletingLastPathComponent().appendingPathComponent("undo.gpx")
            try Data("<gpx><trk><trkseg><trkpt lat=\"32\" lon=\"122\"/><trkpt lat=\"32.01\" lon=\"122.01\"/><trkpt lat=\"32.02\" lon=\"122.02\"/></trkseg></trk></gpx>".utf8).write(to: url)
            model.importGPX(url)
            XCTAssertEqual(model.route.count, 3)
            model.undoRoutePoint()
            XCTAssertEqual(model.route, original)
        }
    }

    func testSpeedProfilesRememberAdjustments() throws {
        try withModel { model in
            model.choosePathSpeedProfile(.walking)
            model.setQuickParameter(\.pathSpeedKmh, value: 12)
            model.choosePathSpeedProfile(.driving)
            model.setQuickParameter(\.pathSpeedKmh, value: 180)
            model.choosePathSpeedProfile(.walking)
            XCTAssertEqual(Double(model.draft.pathSpeedKmh), 12)
            model.choosePathSpeedProfile(.driving)
            XCTAssertEqual(Double(model.draft.pathSpeedKmh), 180)
            model.choosePathSpeedProfile(.custom)
            model.setQuickParameter(\.pathSpeedKmh, value: 500)
            XCTAssertEqual(model.target.pathSpeedMps, 500 / 3.6, accuracy: 0.001)
        }
    }

    func testFavoriteSelectionAndTwoTapRemoval() throws {
        try withModel { model in
            model.setPoint(latitude: 31, longitude: 121)
            model.addFavorite(name: "测试收藏")
            let favorite = try XCTUnwrap(model.currentFavorite)
            model.setPoint(latitude: 32, longitude: 122)
            XCTAssertNil(model.currentFavorite)
            model.useFavorite(favorite)
            XCTAssertEqual(model.currentFavorite?.id, favorite.id)
            model.requestFavoriteRemoval()
        XCTAssertEqual(model.toast, L10n.text("再点一次取消收藏"))
            XCTAssertEqual(model.favorites.count, 1)
            model.requestFavoriteRemoval()
            XCTAssertNil(model.currentFavorite)
            XCTAssertTrue(model.favorites.isEmpty)
        }
    }
}

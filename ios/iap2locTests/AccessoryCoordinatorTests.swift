import XCTest
@testable import iap2loc

/// Manual scheduling exercises cancellation races without wall-clock sleeps or a private endpoint.
final class AccessoryCoordinatorTests: XCTestCase {
    private final class Driver: AccessorySessionManaging {
        var rates: [Int] = []
        var closes = 0
        var snapshots: [SessionSnapshot] = []
        var completeClose: (() -> Void)?
        var deferredClose = false
        func open(rate: Int, completion: @escaping () -> Void) { rates.append(rate); completion() }
        func close(completion: @escaping () -> Void) {
            closes += 1
            if deferredClose { completeClose = completion } else { completion() }
        }
    }

    @MainActor private final class Harness {
        let driver = Driver()
        var jobs: [() -> Void] = []
        var reporting = false
        var unavailable: String?
        lazy var coordinator = AccessoryCoordinator(
            driver: driver, unavailableReason: { [unowned self] in unavailable },
            startReporting: { [unowned self] in reporting = true },
            stopReporting: { [unowned self] in reporting = false },
            schedule: { [unowned self] _, action in
                jobs.append(action)
                // Intentionally allow cancelled callbacks to run, as a callback may already be queued.
                return {}
            })

        func snapshot(_ stage: SessionStage, subscribed: Bool = false, authenticationFailed: Bool = false) -> SessionSnapshot {
            SessionSnapshot(id: "test", label: "test", stage: stage, link: "Normal", sent: 0,
                            error: stage == .failed ? "disconnected" : nil, hasIdentity: true,
                            identification: .accepted, authenticationFailed: authenticationFailed,
                            subscribed: subscribed, authenticated: stage == .waitingSubscription || subscribed)
        }
    }

    @MainActor func testDuplicateStartsAndWaitingSubscriptionDoNotPretendToStream() async {
        let h = Harness(), c: AccessoryCoordinator
        c = h.coordinator
        c.startLocation(rate: 250)
        c.startLocation(rate: 500)
        XCTAssertEqual(h.driver.rates, [250])
        c.refresh(snapshots: [h.snapshot(.waitingSubscription)])
        XCTAssertEqual(c.link, .ready)
        XCTAssertEqual(c.location, .preparing)
        c.refresh(snapshots: [h.snapshot(.streaming, subscribed: true)])
        XCTAssertEqual(c.location, .running)
    }

    @MainActor func testRetriesAreBoundedAndForegroundCannotRestartAnExhaustedRun() async {
        let h = Harness(), c: AccessoryCoordinator
        c = h.coordinator
        c.startLocation(rate: 250)
        for index in 0..<AccessoryCoordinator.maxRetries {
            c.refresh(snapshots: [h.snapshot(.failed)])
            c.refresh(snapshots: [h.snapshot(.failed)])
            XCTAssertEqual(h.jobs.count, index + 1)
            h.jobs[index]()
        }
        c.refresh(snapshots: [h.snapshot(.failed)])
        guard case .failed = c.location else { return XCTFail("expected exhausted run") }
        XCTAssertFalse(c.isLocationDesired)
        XCTAssertFalse(h.reporting)
        XCTAssertEqual(h.driver.closes, 1)
        for _ in 0..<5 { c.resumeIfNeeded(); c.refresh(snapshots: []) }
        XCTAssertEqual(h.driver.rates.count, 4)
        c.retryNow(rate: 500)
        XCTAssertEqual(h.driver.rates.last, 500)
        XCTAssertEqual(c.retryCount, 0)
    }

    @MainActor func testOldRetryCannotResurrectAStoppedOrNewRun() async {
        let h = Harness(), c: AccessoryCoordinator
        c = h.coordinator
        c.startLocation(rate: 250)
        c.refresh(snapshots: [h.snapshot(.failed)])
        c.stopLocation()
        h.jobs[0]()
        XCTAssertEqual(c.location, .idle)
        XCTAssertEqual(h.driver.rates.count, 1)
        c.startLocation(rate: 500)
        h.jobs[0]()
        XCTAssertEqual(h.driver.rates, [250, 500])
    }

    @MainActor func testStoppingRemainsVisibleUntilTeardownCompletesAndBlocksNewStarts() async {
        let h = Harness(), c: AccessoryCoordinator
        c = h.coordinator
        c.startLocation(rate: 250)
        h.driver.deferredClose = true
        c.stopLocation()
        XCTAssertEqual(c.location, .stopping)
        c.startLocation(rate: 500)
        c.stopLocation()
        XCTAssertEqual(h.driver.rates, [250])
        XCTAssertEqual(h.driver.closes, 1)
        h.driver.completeClose?()
        XCTAssertEqual(c.location, .idle)
    }

    @MainActor func testRecoveryCancelsAnAlreadyQueuedRetry() async {
        let h = Harness(), c: AccessoryCoordinator
        c = h.coordinator
        c.startLocation(rate: 250)
        c.refresh(snapshots: [h.snapshot(.failed)])
        c.refresh(snapshots: [h.snapshot(.streaming, subscribed: true)])
        h.jobs[0]()
        XCTAssertEqual(c.location, .running)
        XCTAssertEqual(h.driver.rates, [250])
    }

    @MainActor func testMissingAndStoppedSessionsUseTheSameBoundedRetryPolicy() async {
        let h = Harness(), c: AccessoryCoordinator
        c = h.coordinator
        c.startLocation(rate: 250)
        c.refresh(snapshots: [])
        XCTAssertEqual(h.jobs.count, 1)
        h.jobs[0]()
        c.refresh(snapshots: [h.snapshot(.stopped)])
        XCTAssertEqual(h.jobs.count, 2)
        XCTAssertEqual(c.retryCount, 2)
    }

    @MainActor func testUnavailableEndpointAndAuthenticationRejectionReleaseResources() async {
        let h = Harness(), c: AccessoryCoordinator
        c = h.coordinator
        h.unavailable = "endpoint unavailable"
        c.startLocation(rate: 250)
        XCTAssertTrue(h.driver.rates.isEmpty)
        XCTAssertEqual(c.link, .unavailable("endpoint unavailable"))
        h.unavailable = nil
        c.retryNow(rate: 250)
        c.refresh(snapshots: [h.snapshot(.authenticating, authenticationFailed: true)])
        XCTAssertFalse(c.isLocationDesired)
        XCTAssertFalse(h.reporting)
        XCTAssertTrue(h.jobs.isEmpty)
        guard case .failed = c.location else { return XCTFail("expected authentication failure") }
    }

    @MainActor func testMissingIdentityHasAnActionableFailureInsteadOfWaitingForever() async {
        let h = Harness(), c: AccessoryCoordinator
        c = h.coordinator
        c.startLocation(rate: 250)
        var snapshot = h.snapshot(.authenticating)
        snapshot.hasIdentity = false
        c.refresh(snapshots: [snapshot])
        guard case let .failed(message) = c.location else { return XCTFail("expected missing identity failure") }
        XCTAssertTrue(message.contains(L10n.text("设置")))
        XCTAssertFalse(h.reporting)
        XCTAssertEqual(h.driver.closes, 1)
        XCTAssertTrue(h.jobs.isEmpty)
    }

    @MainActor func testRetryDoesNotStartAnIdleLocation() async {
        let h = Harness()
        h.coordinator.retryNow(rate: 250)
        XCTAssertTrue(h.driver.rates.isEmpty)
        XCTAssertEqual(h.coordinator.location, .idle)
    }
}

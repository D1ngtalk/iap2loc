import XCTest
import CoreLocation
@testable import iap2loc

final class LocationStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func fix(accessory: Bool = true, age: TimeInterval = 0, accuracy: Double = 5) -> ReportedLocation {
        // Decision fixtures are plain observations, never injected into the running app.
        ReportedLocation(coordinate: CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737),
                         accuracy: accuracy, timestamp: now.addingTimeInterval(-age),
                         producedByAccessory: accessory, simulatedBySoftware: false, now: now)!

    }
    private func input(fix: ReportedLocation? = nil) -> LocationStatusInput {
        LocationStatusInput(credentialsValid: true, authenticationRejected: false,
                            connected: true, running: true, fix: fix, connectionBeganAt: now.addingTimeInterval(-10), distanceMeters: 0, radiusMeters: 5)
    }
    func testFourStatesUseCredentialsConnectionAndSystemFeedback() {
        var value = input(fix: fix())
        XCTAssertEqual(value.resolve(at: now).status, .effective)
        value.fix = fix(accessory: false)
        XCTAssertEqual(value.resolve(at: now).status, .ineffective)
        value.connected = false
        XCTAssertEqual(value.resolve(at: now).status, .stopped)
        value.credentialsValid = false
        XCTAssertEqual(value.resolve(at: now).status, .unauthenticated)
    }
    func testConnectionOrRunningAloneNeverProvesAdoption() {
        var value = input()
        XCTAssertEqual(value.resolve(at: now).status, .ineffective)
        value.fix = fix()
        value.running = false
        XCTAssertEqual(value.resolve(at: now).status, .ineffective)
        value.running = true
        value.authenticationRejected = true
        XCTAssertEqual(value.resolve(at: now).status, .unauthenticated)
    }
    func testStaleAndPreviousSessionFixesCannotProveAdoption() {
        for observation in [fix(age: 31), fix(age: 11)] {
            XCTAssertEqual(input(fix: observation).resolve(at: now).status, .ineffective)
        }
    }
    func testLiveActivityUsesIdenticalStatusAndExpiresSuspendedConfirmation() throws {
        let snapshot = input(fix: fix()).resolve(at: now)
        let decoded = try JSONDecoder().decode(LocationStatusSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(snapshot.status, .effective)
        XCTAssertEqual(decoded.status(at: now), snapshot.status)
        XCTAssertEqual(decoded.status(at: now.addingTimeInterval(30)), .ineffective)
        XCTAssertEqual(decoded.status(at: now, stale: true), .ineffective)
        for state in [LocationStatus.stopped, .unauthenticated, .ineffective] {
            let ended = LocationStatusSnapshot(status: state, observedAt: now, validUntil: nil)
            XCTAssertEqual(ended.status(at: now, stale: true), state)
        }
    }
    func testSourceMetadataAdapterCopiesOnlyWhatCoreLocationActuallyReturns() throws {
        let requested = CLLocationSourceInformation(softwareSimulationState: false, andExternalAccessoryState: true)
        let location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737),
            altitude: 3, horizontalAccuracy: 5, verticalAccuracy: 1, course: 0, courseAccuracy: 1,
            speed: 0, speedAccuracy: 1, timestamp: now, sourceInfo: requested)
        let observation = try XCTUnwrap(ReportedLocation(location, now: now))
        print("Source metadata requested=\(requested.isProducedByAccessory), CLLocation=\(String(describing: location.sourceInformation?.isProducedByAccessory))")
        XCTAssertEqual(observation.producedByAccessory, location.sourceInformation?.isProducedByAccessory)
        XCTAssertEqual(observation.simulatedBySoftware, location.sourceInformation?.isSimulatedBySoftware)
        XCTAssertEqual(observation.timestamp, location.timestamp)
        XCTAssertEqual(observation.accuracy, location.horizontalAccuracy)
        XCTAssertEqual(observation.coordinate.latitude, location.coordinate.latitude)
        XCTAssertEqual(observation.coordinate.longitude, location.coordinate.longitude)
    }
    func testReportedLocationKeepsRawCoordinatesAndIndependentAccuracyLimits() {
        let observation = fix(accuracy: 250)
        XCTAssertEqual(observation.latitude, 31.2304)
        XCTAssertEqual(observation.longitude, 121.4737)
        XCTAssertTrue(observation.isVisible(at: now))
        XCTAssertEqual(input(fix: observation).resolve(at: now).status, .effective,
                       "accuracy is independent of the confirmed system source")
        XCTAssertFalse(fix(accuracy: 501).isVisible(at: now))
        XCTAssertFalse(fix(age: 30).isVisible(at: now))
        let invalid = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 91, longitude: 0),
                                 altitude: 0, horizontalAccuracy: 1, verticalAccuracy: 1, timestamp: now)
        XCTAssertNil(ReportedLocation(invalid, now: now))
        let inaccurate = CLLocation(coordinate: observation.coordinate, altitude: 0,
                                   horizontalAccuracy: -1, verticalAccuracy: 1, timestamp: now)
        XCTAssertNil(ReportedLocation(inaccurate, now: now))
    }
}

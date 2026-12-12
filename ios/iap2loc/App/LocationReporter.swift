import Foundation
import CoreLocation
import Combine

/// Core Location observations, independently of the editable target and iAP2 connection.
final class LocationReporter: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var status: CLAuthorizationStatus = .notDetermined
    @Published private(set) var lastLocation: CLLocation?
    @Published private(set) var fix: ReportedLocation?
    @Published private(set) var producedByAccessory: Bool?
    @Published private(set) var detail: String?

    private(set) var history = LocationFixHistory()
    private let manager = CLLocationManager()
    private var running = false
    private var fixRequested = false
    private var foregroundMonitoring = false

    var isAuthorized: Bool {
        status == .authorizedWhenInUse || status == .authorizedAlways
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        status = manager.authorizationStatus
    }

    func requestPermission() {
        manager.requestWhenInUseAuthorization()
    }

    func setForegroundMonitoring(_ enabled: Bool) {
        foregroundMonitoring = enabled
        updateMonitoring()
    }

    /// A foreground map action needs one fix, not a background location session.
    func requestFix() {
        detail = nil
        fixRequested = true
        if isAuthorized {
            manager.requestLocation()
        } else if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            fixRequested = false
            detail = L10n.text("定位权限已关闭，请在系统设置中允许 iap2loc 使用定位")
        }
    }

    /// Keeps the app alive while it streams: without location updates iOS suspends the process and
    /// the accessory endpoint goes silent.
    func start() {
        running = true
        updateMonitoring()
    }

    func stop() {
        running = false
        updateMonitoring()
    }

    private func updateMonitoring() {
        manager.allowsBackgroundLocationUpdates = running && isAuthorized
        if isAuthorized && (running || foregroundMonitoring) {
            manager.pausesLocationUpdatesAutomatically = false
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        status = manager.authorizationStatus
        if fixRequested && isAuthorized { manager.requestLocation() }
        if status == .denied || status == .restricted {
            fixRequested = false
            fix = nil
            history.clear()
            lastLocation = nil
            producedByAccessory = nil
            detail = L10n.text("定位权限已关闭，请在系统设置中允许 iap2loc 使用定位")
        }
        updateMonitoring()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let now = Date()
        history.record(locations.compactMap { ReportedLocation($0, now: now) }, now: now)
        guard let location = locations.filter({ ReportedLocation($0, now: now) != nil })
            .max(by: { $0.timestamp < $1.timestamp }),
              let observation = ReportedLocation(location, now: now),
              fix == nil || observation.timestamp >= fix!.timestamp else { return }
        lastLocation = location
        fix = observation
        fixRequested = false
        producedByAccessory = location.sourceInformation?.isProducedByAccessory
        detail = nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        detail = error.localizedDescription
    }
}

import CoreLocation
import MapKit

/// MapKit's regional coordinate plane is verified against independent raw Core Location fixes.
/// No inference from language, SIM, time zone or a geographic bounding box selects a projection.
/// Unverified maps retain the public WGS-84 contract. Only native map boundaries are converted;
/// device fixes, manual coordinates, favorites, GPX and NMEA stay WGS-84.
struct MapDatum: Equatable {
    enum Projection: String { case wgs84 = "WGS-84", gcj02 = "GCJ-02" }
    private(set) var confirmedProjection: Projection?
    var projection: Projection { confirmedProjection ?? .wgs84 }
    var policyDescription: String {
        confirmedProjection.map { L10n.text("自动（已验证 \($0.rawValue)）") } ?? L10n.text("自动（等待地图坐标验证）")
    }

    /// Pair near-simultaneous fixes. A stationary accessory target also permits MapKit's slower
    /// update cadence, provided its observation was taken after that target was selected.
    @discardableResult
    mutating func observe(system: ReportedLocation?, map: ReportedLocation?,
                          stationaryTargetSince: Date? = nil, stationarySystemSince: Date? = nil, now: Date = Date()) -> Bool {
        guard let system, let map, system.isVisible(at: now), map.isVisible(at: now),
              Self.sourcesCanMatch(system, map) else { return false }
        let simultaneous = abs(system.timestamp.timeIntervalSince(map.timestamp)) <= 2
        let stationary = stationaryTargetSince.map {
            system.producedByAccessory == true && map.producedByAccessory == true &&
                min(system.timestamp, map.timestamp) >= $0
        } ?? false
        let observedStationary = stationarySystemSince.map {
            min(system.timestamp, map.timestamp) >= $0
        } ?? false
        guard simultaneous || stationary || observedStationary else { return false }
        let directError = Geo.distance(system.point, map.point)
        let shifted = Gcj02.fromWgs(system.point)
        // Where both representations coincide there is no evidence to change an existing policy.
        guard Geo.distance(system.point, shifted) >= 100 else { return false }
        let shiftedError = Geo.distance(shifted, map.point)
        let candidate: Projection
        if shiftedError <= 8 && directError >= 100 { candidate = .gcj02 }
        else if directError <= 8 && shiftedError >= 100 { candidate = .wgs84 }
        else { return false }
        guard candidate != confirmedProjection else { return false }
        confirmedProjection = candidate
        return true
    }

    private static func sourcesCanMatch(_ system: ReportedLocation, _ map: ReportedLocation) -> Bool {
        // Missing metadata is not evidence of a different provider. An explicit contradiction is.
        guard let systemSource = system.producedByAccessory, let mapSource = map.producedByAccessory else { return true }
        return systemSource == mapSource
    }

    /// Pair real samples before comparing representations; no accessory session is required.
    static func matchingSystemFix(in history: [ReportedLocation], for map: ReportedLocation,
                                  now: Date = Date()) -> (fix: ReportedLocation, stationarySince: Date?)? {
        guard map.isFresh(at: now) else { return nil }
        let usable = history.filter {
            $0.isVisible(at: now) && sourcesCanMatch($0, map)
        }.sorted { $0.timestamp < $1.timestamp }
        guard let nearest = usable.min(by: {
            abs($0.timestamp.timeIntervalSince(map.timestamp)) < abs($1.timestamp.timeIntervalSince(map.timestamp))
        }) else { return nil }
        if abs(nearest.timestamp.timeIntervalSince(map.timestamp)) <= 2 { return (nearest, nil) }
        guard let anchor = usable.lastIndex(where: { $0.timestamp <= map.timestamp }) else { return nil }
        let window = Array(usable[anchor...])
        guard window.count >= 2, let first = window.first, let last = window.last,
              first.timestamp <= map.timestamp, last.timestamp.timeIntervalSince(now) >= -5,
              window.allSatisfy({ Geo.distance($0.point, last.point) <= 3 }),
              zip(window, window.dropFirst()).allSatisfy({ $1.timestamp.timeIntervalSince($0.timestamp) <= 5 }) else {
            return nil
        }
        return (last, first.timestamp)
    }

    @discardableResult
    mutating func observe(systemHistory: [ReportedLocation], map: ReportedLocation?, now: Date = Date()) -> Bool {
        guard let map, let pair = Self.matchingSystemFix(in: systemHistory, for: map, now: now) else { return false }
        return observe(system: pair.fix, map: map, stationarySystemSince: pair.stationarySince, now: now)
    }

    func wgs(fromMap coordinate: CLLocationCoordinate2D) -> GeoPoint {
        wgs(fromMap: GeoPoint(coordinate.latitude, coordinate.longitude))
    }
    func wgs(fromMap latitude: Double, _ longitude: Double) -> GeoPoint {
        wgs(fromMap: GeoPoint(latitude, longitude))
    }
    func wgs(fromMap point: GeoPoint) -> GeoPoint {
        projection == .gcj02 ? Gcj02.toWgs(point) : point
    }
    func map(_ point: GeoPoint) -> CLLocationCoordinate2D {
        let projected = projection == .gcj02 ? Gcj02.fromWgs(point) : point
        return CLLocationCoordinate2D(latitude: projected.latitude, longitude: projected.longitude)
    }
    func map(latitude: Double, longitude: Double) -> CLLocationCoordinate2D {
        map(GeoPoint(latitude, longitude))
    }
    static func wgs(fromDevice location: CLLocation) -> GeoPoint {
        GeoPoint(location.coordinate.latitude, location.coordinate.longitude)
    }
}

/// Keep the original map selection until its coordinate plane has been verified. Reprojection is
/// always derived from that original, so repeated policy updates cannot accumulate conversions.
struct NativeMapSelection {
    let native: GeoPoint
    var applied: GeoPoint
    func resolved(in datum: MapDatum) -> GeoPoint { datum.wgs(fromMap: native) }
}

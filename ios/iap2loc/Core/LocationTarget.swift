import Foundation

struct LocationFix {
    var latitude: Double
    var longitude: Double
    var altitudeMeters: Double?
    var speedMetersPerSecond: Double?
    var bearingDegrees: Double?
    var accuracyMeters: Double?
    var quality: Int
    var satellites: Int
}

/// How the target moves. Adding a mode means adding a branch in `next()`.
enum TargetMode: String {
    case point
    case path
}

enum PathSpeedProfile: String, CaseIterable, Identifiable {
    case walking, driving, custom
    var id: Self { self }
    var title: String { switch self { case .walking: return L10n.text("行走"); case .driving: return L10n.text("驾车"); case .custom: return L10n.text("自定义") } }
    var range: ClosedRange<Double> {
        switch self { case .walking: return 0...20; case .driving: return 5...200; case .custom: return 0...500 }
    }
}

/// Partial update coming from the UI; every field is optional.
struct TargetUpdate {
    var mode: TargetMode?
    /// nil keeps the current route, an empty list clears it.
    var route: [RouteVertex]?
    var pathSpeedMps: Double?
    var pathLoop: Bool?
    var pathSpeedJitterMps: Double?
    var pathRealism: Bool?
    var latitude: Double?
    var longitude: Double?
    var altitude: Double?
    var accuracy: Double?
    var speed: Double?
    var bearing: Double?
    var jitterMeters: Double?
    var jitterAccuracy: Bool?
    var accuracyMin: Double?
    var accuracyMax: Double?
    var quality: Int?
    var satellites: Int?
    var jitterAltitude: Bool?
    var altitudeMin: Double?
    var altitudeMax: Double?
    var clearAccuracy = false
}

struct TargetState: Equatable {
    var mode: TargetMode
    var latitude: Double
    var longitude: Double
    var altitude: Double?
    var accuracy: Double?
    var speed: Double?
    var bearing: Double?
    var jitterMeters: Double
    var jitterAccuracy: Bool
    var accuracyMin: Double
    var accuracyMax: Double
    var jitterAltitude: Bool
    var altitudeMin: Double
    var altitudeMax: Double
    var resolvedLatitude: Double
    var resolvedLongitude: Double
    var resolvedAccuracy: Double?
    var resolvedAltitude: Double?
    var routePoints: Int
    var routeLengthMeters: Double
    var pathTravelledMeters: Double
    var pathSpeedMps: Double
    var pathLoop: Bool
    var pathDurationSeconds: Double
    var pathTimed: Bool
    var pathSpeedJitterMps: Double
    var resolvedPathSpeedMps: Double
    var pathRealism: Bool
    var quality: Int
    var satellites: Int
}

/// The live target shared by every running session. Changing it takes effect on the next tick, so
/// the map can be clicked without reconnecting anything.
final class LocationTarget {
    /// Refuse absurd payloads; a GPX with more vertices than this is downsampled by the UI.
    static let maxRoutePoints = 20_000

    private let gate = NSLock()
    private let clock: () -> Int64
    private let random: () -> Double

    private var mode: TargetMode = .point
    private var latitude: Double
    private var longitude: Double
    private var altitudeMeters: Double?
    private var accuracyMeters: Double?
    private var speedMetersPerSecond: Double?
    private var bearingDegrees: Double?
    private var offsetAngle: Double?
    private var offsetUnitDistance: Double?
    private var jitterMeters = 0.0
    private var jitterAccuracy = false
    private var accuracyMinMeters = 3.0
    private var accuracyMaxMeters = 12.0
    private var quality = 1
    private var satellites = 8
    private var jitterAltitude = false
    private var altitudeMinMeters = 5.0
    private var altitudeMaxMeters = 20.0

    private var route: RoutePath?
    private var routeSignature: Int64 = 0
    private var pathSpeedMps = 1.4
    private var pathLoop = true
    private var pathAdvancing = false
    private var pathSpeedJitterMps = 0.0
    private var resolvedPathSpeedMps = 1.4
    private var speedRollTicks: Int64?
    private var pathRealism = false
    private var jitteredPathSpeedMps = 1.4
    private var realismTicks: Int64?
    private var pathTimeScale = 1.0
    private var seekedAtEnd = false
    private var pathAnchorTicks: Int64
    private var pathAnchorMeters = 0.0
    private var pathAnchorSeconds = 0.0

    // A point session reuses one offset vector. Coordinates/radius can move or resize it,
    // while unrelated parameter edits and outgoing fixes never choose a new random vector.
    private var resolvedLatitude: Double
    private var resolvedLongitude: Double
    private var resolvedAccuracyMeters: Double?
    private var resolvedAltitudeMeters: Double?

    init(latitude: Double, longitude: Double,
         clock: @escaping () -> Int64 = { Monotonic.millis() },
         random: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.clock = clock
        self.random = random
        let initial = Geo.normalize(GeoPoint(latitude, longitude))
        self.latitude = initial.latitude
        self.longitude = initial.longitude
        self.resolvedLatitude = initial.latitude
        self.resolvedLongitude = initial.longitude
        self.pathAnchorTicks = clock()
        resolve()
    }

    func apply(_ update: TargetUpdate) {
        gate.lock()
        defer { gate.unlock() }

        rollPathSpeedIfNeeded()
        let oldLatitude = latitude
        let oldLongitude = longitude
        let oldAccuracy = accuracyMeters
        let oldAltitude = altitudeMeters
        let oldJitterMeters = jitterMeters
        let oldJitterAccuracy = jitterAccuracy
        let oldAccuracyMin = accuracyMinMeters
        let oldAccuracyMax = accuracyMaxMeters
        let oldJitterAltitude = jitterAltitude
        let oldAltitudeMin = altitudeMinMeters
        let oldAltitudeMax = altitudeMaxMeters

        var restartPath = false

        if let next = update.mode, next != mode {
            mode = next
            restartPath = true
        }

        if let vertices = update.route {
            let next: RoutePath? = vertices.isEmpty ? nil : RoutePath(Array(vertices.prefix(LocationTarget.maxRoutePoints)))
            let signature = next?.signature ?? 0
            if signature != routeSignature || (next?.count ?? 0) != (route?.count ?? 0) {
                route = next
                routeSignature = signature
                restartPath = true
            }
        }

        if let next = update.pathLoop, next != pathLoop {
            rebasePath()
            pathLoop = next
        }

        if let speed = update.pathSpeedMps {
            let next = min(500.0 / 3.6, max(0, speed))
            if abs(next - pathSpeedMps) > 1e-9 {
                rebasePath()
                pathSpeedMps = next
                resolvedPathSpeedMps = next
                jitteredPathSpeedMps = next
                realismTicks = nil
                speedRollTicks = nil
            }
        }
        if let jitter = update.pathSpeedJitterMps, jitter.isFinite, jitter != pathSpeedJitterMps {
            rebasePath()
            pathSpeedJitterMps = min(50, max(0, jitter))
            resolvedPathSpeedMps = pathSpeedMps
            jitteredPathSpeedMps = pathSpeedMps
            realismTicks = nil
            speedRollTicks = nil
        }

        if let realism = update.pathRealism, realism != pathRealism {
            rebasePath()
            pathRealism = realism
            pathTimeScale = 1
            resolvedPathSpeedMps = jitteredPathSpeedMps
            realismTicks = nil
        }

        if let value = update.latitude, value.isFinite { latitude = Geo.normalizeLatitude(value) }
        if let value = update.longitude, value.isFinite { longitude = Geo.normalizeLongitude(value) }
        if let value = update.altitude { altitudeMeters = value }
        if update.clearAccuracy { accuracyMeters = nil }
        else if let value = update.accuracy { accuracyMeters = value }
        if let value = update.speed { speedMetersPerSecond = value }
        if let value = update.bearing { bearingDegrees = value }
        if let value = update.jitterMeters { jitterMeters = max(0, value) }
        if let value = update.jitterAccuracy { jitterAccuracy = value }
        if let value = update.accuracyMin { accuracyMinMeters = max(0.1, value) }
        if let value = update.accuracyMax { accuracyMaxMeters = max(accuracyMinMeters, value) }
        if let value = update.quality { quality = min(8, max(0, value)) }
        if let value = update.satellites { satellites = min(99, max(0, value)) }
        if let value = update.jitterAltitude { jitterAltitude = value }
        if let value = update.altitudeMin { altitudeMinMeters = value }
        if let value = update.altitudeMax { altitudeMaxMeters = max(altitudeMinMeters, value) }

        if restartPath {
            pathAnchorMeters = 0
            pathAnchorSeconds = 0
            pathAnchorTicks = clock()
            seekedAtEnd = false
            pathTimeScale = 1
            realismTicks = nil
        }

        // The jitter is rolled once per real change. The UI re-sends every field on each
        // keystroke, so identical values must not re-roll behind the user's back.
        let positionChanged = latitude != oldLatitude || longitude != oldLongitude
        let jitterChanged = abs(jitterMeters - oldJitterMeters) > 1e-9 ||
            jitterAccuracy != oldJitterAccuracy ||
            abs(accuracyMinMeters - oldAccuracyMin) > 1e-9 ||
            abs(accuracyMaxMeters - oldAccuracyMax) > 1e-9 ||
            jitterAltitude != oldJitterAltitude ||
            abs(altitudeMinMeters - oldAltitudeMin) > 1e-9 ||
            abs(altitudeMaxMeters - oldAltitudeMax) > 1e-9

        if positionChanged || jitterChanged || restartPath {
            resolve()
        } else {
            if !jitterAccuracy && accuracyMeters != oldAccuracy { resolvedAccuracyMeters = accuracyMeters }
            if !jitterAltitude && altitudeMeters != oldAltitude { resolvedAltitudeMeters = altitudeMeters }
        }
    }

    /// A user-started point session gets one fresh offset; edits reuse its direction and radius fraction.
    func rerollPointOffset() {
        gate.lock(); defer { gate.unlock() }
        guard mode == .point else { return }
        offsetAngle = nil
        offsetUnitDistance = nil
        resolve()
    }

    func snapshot() -> TargetState {
        gate.lock()
        defer { gate.unlock() }
        rollPathSpeedIfNeeded()
        return TargetState(
            mode: mode,
            latitude: latitude, longitude: longitude,
            altitude: altitudeMeters, accuracy: accuracyMeters,
            speed: speedMetersPerSecond, bearing: bearingDegrees,
            jitterMeters: jitterMeters, jitterAccuracy: jitterAccuracy,
            accuracyMin: accuracyMinMeters, accuracyMax: accuracyMaxMeters,
            jitterAltitude: jitterAltitude, altitudeMin: altitudeMinMeters, altitudeMax: altitudeMaxMeters,
            resolvedLatitude: resolvedLatitude, resolvedLongitude: resolvedLongitude,
            resolvedAccuracy: resolvedAccuracyMeters, resolvedAltitude: resolvedAltitudeMeters,
            routePoints: route?.count ?? 0,
            routeLengthMeters: route?.lengthMeters ?? 0,
            pathTravelledMeters: route == nil ? 0 : currentSample().distanceMeters,
            pathSpeedMps: pathSpeedMps,
            pathLoop: pathLoop,
            pathDurationSeconds: route?.durationSeconds ?? 0,
            pathTimed: route?.hasTimeline ?? false,
            pathSpeedJitterMps: pathSpeedJitterMps,
            resolvedPathSpeedMps: !pathAdvancing || (!pathLoop && currentSample().distanceMeters >= (route?.lengthMeters ?? 0))
                ? 0 : route?.hasTimeline == true ? currentSample().speedMetersPerSecond * pathTimeScale : resolvedPathSpeedMps,
            pathRealism: pathRealism,
            quality: quality,
            satellites: satellites
        )
    }

    /// The fix for right now. Jitter was already rolled when the target was set.
    func next() -> LocationFix {
        gate.lock()
        defer { gate.unlock() }
        rollPathSpeedIfNeeded()

        if mode == .path, let current = route, current.isUsable {
            let sample = currentSample()
            return LocationFix(
                latitude: sample.point.latitude,
                longitude: sample.point.longitude,
                altitudeMeters: sample.point.altitude ?? resolvedAltitudeMeters,
                speedMetersPerSecond: !pathAdvancing || (!pathLoop && sample.distanceMeters >= current.lengthMeters)
                    ? 0 : current.hasTimeline ? sample.speedMetersPerSecond * pathTimeScale : resolvedPathSpeedMps,
                bearingDegrees: sample.bearing,
                accuracyMeters: resolvedAccuracyMeters,
                quality: quality,
                satellites: satellites
            )
        }

        return LocationFix(
            latitude: resolvedLatitude, longitude: resolvedLongitude,
            altitudeMeters: resolvedAltitudeMeters,
            speedMetersPerSecond: speedMetersPerSecond,
            bearingDegrees: bearingDegrees,
            accuracyMeters: resolvedAccuracyMeters,
            quality: quality,
            satellites: satellites
        )
    }

    /// Where the path is right now: GPX timing when available, constant speed otherwise.
    private func currentSample(at ticks: Int64? = nil) -> RouteSample {
        guard let current = route else {
            return RouteSample(point: GeoPoint(latitude, longitude), bearing: 0, speedMetersPerSecond: 0, distanceMeters: 0)
        }
        let elapsed = pathAdvancing ? Double(max(0, (ticks ?? clock()) - pathAnchorTicks)) / 1000.0 : 0

        if seekedAtEnd && elapsed == 0 { return current.at(current.lengthMeters) }
        if current.hasTimeline {
            return current.atTime(pathAnchorSeconds + elapsed * pathTimeScale, loop: pathLoop)
        }

        let distance = pathAnchorMeters + resolvedPathSpeedMps * elapsed
        let length = current.lengthMeters
        if length <= 0 { return current.at(0) }

        if pathLoop {
            return current.at(distance.truncatingRemainder(dividingBy: length))
        }
        return current.at(min(distance, length))
    }

    /// Keeps the current position when speed or looping changes mid-path.
    private func rebasePath(at ticks: Int64? = nil) {
        let now = ticks ?? clock()
        let elapsed = pathAdvancing ? Double(max(0, now - pathAnchorTicks)) / 1000.0 : 0
        if let current = route {
            if current.hasTimeline {
                pathAnchorSeconds += elapsed * pathTimeScale
            } else if current.isUsable {
                pathAnchorMeters = currentSample(at: now).distanceMeters
            }
        }
        if elapsed > 0 { seekedAtEnd = false }
        pathAnchorTicks = now
    }

    /// Only the lifecycle/status owner permits movement; no elapsed time accrues while paused.
    func setPathActive(_ active: Bool) {
        gate.lock()
        defer { gate.unlock() }
        guard active != pathAdvancing else { return }
        rollPathSpeedIfNeeded()
        rebasePath()
        pathAdvancing = active
        speedRollTicks = nil
        realismTicks = nil
    }

    func seekPath(to fraction: Double) {
        guard fraction.isFinite else { return }
        gate.lock()
        defer { gate.unlock() }
        guard let route, route.isUsable else { return }
        let progress = min(1, max(0, fraction))
        pathAnchorMeters = progress * route.lengthMeters
        pathAnchorSeconds = route.time(atDistance: pathAnchorMeters)
        pathAnchorTicks = clock()
        seekedAtEnd = progress >= 1
        realismTicks = nil
    }

    private func rollPathSpeedIfNeeded() {
        guard mode == .path, pathAdvancing else { return }
        let now = clock()
        if pathRealism {
            // Integrate turn slowdown in bounded steps, even when the UI/sender samples slowly.
            var steps = 0
            while pathAnchorTicks < now && steps < 2000 {
                updatePathVelocity(at: pathAnchorTicks)
                rebasePath(at: min(now, pathAnchorTicks + 200))
                steps += 1
            }
            if pathAnchorTicks < now { rebasePath(at: now) }
            updatePathVelocity(at: now)
            return
        }
        guard pathSpeedJitterMps > 0, route?.hasTimeline != true,
              speedRollTicks.map({ now - $0 >= 1000 }) ?? true else { return }
        rebasePath()
        updatePathVelocity(at: now)
    }

    private func updatePathVelocity(at ticks: Int64) {
        if pathSpeedJitterMps > 0, route?.hasTimeline != true,
           speedRollTicks.map({ ticks - $0 >= 1000 }) ?? true {
            jitteredPathSpeedMps = max(0, pathSpeedMps + (random() * 2 - 1) * pathSpeedJitterMps)
            speedRollTicks = ticks
        }
        let sample = currentSample(at: ticks)
        let speed = route?.hasTimeline == true ? sample.speedMetersPerSecond : jitteredPathSpeedMps
        let scale = pathRealism ? route?.turnSpeedScale(at: sample.distanceMeters, speed: speed) ?? 1 : 1
        resolvedPathSpeedMps = jitteredPathSpeedMps * scale
        pathTimeScale = scale
        realismTicks = ticks
    }

    /// Resolve the stored offset vector and any explicitly enabled random parameter ranges.
    private func resolve() {
        resolvedLatitude = latitude
        resolvedLongitude = longitude
        resolvedAccuracyMeters = accuracyMeters
        resolvedAltitudeMeters = altitudeMeters

        if jitterMeters > 0 {
            // Uniform inside a disc, so the offset is not biased towards the centre.
            if offsetAngle == nil { offsetAngle = random() * Double.pi * 2 }
            if offsetUnitDistance == nil { offsetUnitDistance = sqrt(random()) }
            let angle = offsetAngle ?? 0
            let distance = (offsetUnitDistance ?? 0) * jitterMeters
            let shifted = Geo.normalize(Geo.offset(GeoPoint(latitude, longitude), distance: distance, angle: angle))
            resolvedLatitude = shifted.latitude
            resolvedLongitude = shifted.longitude
        }

        if jitterAccuracy {
            let span = max(0, accuracyMaxMeters - accuracyMinMeters)
            resolvedAccuracyMeters = round1(accuracyMinMeters + random() * span)
        }

        if jitterAltitude {
            let span = max(0, altitudeMaxMeters - altitudeMinMeters)
            resolvedAltitudeMeters = round1(altitudeMinMeters + random() * span)
        }
    }

    private func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }
}

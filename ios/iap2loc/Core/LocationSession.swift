import Foundation

/// Where identification stands, for the UI: the desktop only logs it.
enum IdentificationState: String {
    case pending
    case accepted
    case rejected
}

/// The accessory brain: answers identification and MFi authentication, then streams NMEA
/// LocationInformation at the requested rate whenever the phone has subscribed. The target is a
/// shared, mutable object so the map can be clicked while the session stays connected.
/// A port of Protocol/LocationSession.cs.
final class LocationSession {
    /// A displacement beyond this is a new target, not jitter or a path step.
    private static let jumpThresholdMeters = 100.0
    /// Reported on the jump frame: about 900 km/h, an airliner rather than a teleport.
    private static let jumpSpeedMetresPerSecond = 250.0

    private struct Subscription {
        var sentences: Set<Int>
        var requestedMs: [Int: Int]
    }

    private let link: Iap2Link
    private let target: LocationTarget
    private let identity: AccessoryIdentity
    private let signer: MfiSigner?
    private let transportComponent: AccessoryTransportComponent?
    private let clock: () -> Date

    private let stateGate = NSLock()
    private let timerQueue = DispatchQueue(label: "iap2.push")

    private var subscribed = false
    private var subscription: Subscription?
    private var lastSent: [Int: Int64] = [:]
    private var lastFixLatitude = 0.0
    private var lastFixLongitude = 0.0
    private var hasLastFix = false
    private var intervalMs: Int
    private var pushedCount = 0
    private var timerActive = false
    private var scheduled: DispatchWorkItem?
    private var disposed = false

    private(set) var identification: IdentificationState = .pending
    private(set) var authenticated = false
    private(set) var authenticationFailed = false

    /// Raised on 0x1D02 (true) or 0x1D03 (false, with the offending parameters).
    let identificationFinished = Event<(Bool, String)>()

    private var csmToken: UUID?

    var isSubscribed: Bool {
        stateGate.lock()
        defer { stateGate.unlock() }
        return subscribed
    }

    // Share only the last complete write with the main actor, never the link lock.
    final class SentPosition: Equatable {
        static func == (lhs: SentPosition, rhs: SentPosition) -> Bool { lhs === rhs }
        private let lock = NSLock()
        private var value: GeoPoint?
        var point: GeoPoint? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func record(_ point: GeoPoint) {
            lock.lock()
            value = point
            lock.unlock()
        }
    }
    let sentPosition = SentPosition()

    var messagesPushed: Int {
        stateGate.lock()
        defer { stateGate.unlock() }
        return pushedCount
    }

    init(link: Iap2Link, target: LocationTarget, identity: AccessoryIdentity, signer: MfiSigner?,
         intervalMs: Int, transportComponent: AccessoryTransportComponent? = nil,
         clock: @escaping () -> Date = { Date() }) {
        self.link = link
        self.target = target
        self.identity = identity
        self.signer = signer
        self.intervalMs = max(10, intervalMs)
        self.transportComponent = transportComponent
        self.clock = clock

        csmToken = link.csmReceived.add { [weak self] message in
            self?.handle(message)
        }
    }

    func setInterval(_ milliseconds: Int) {
        stateGate.lock()
        let next = max(10, milliseconds)
        let changed = next != intervalMs
        if changed { intervalMs = next }
        let active = timerActive
        stateGate.unlock()

        if changed && active { scheduleNow() }
    }

    // MARK: - Messages

    private func handle(_ message: CsmMessage) {
        let parameters = message.parameters
        do {
            switch message.messageId {
            case 0x1D00:
                Log.step("rx 0x1D00 StartIdentification → tx 0x1D01 (transport " +
                         (transportComponent?.label ?? "absent") + ")")
                // USB is the iOS virtual endpoint's component; it uses the minimal message lists
                // from ios-iap2-virtual-endpoint.md §8. Bluetooth keeps the desktop-shaped payload.
                if transportComponent == .usb {
                    link.send(0x1D01, Identification.buildVirtual(identity))
                } else {
                    link.send(0x1D01, Identification.build(identity, component: transportComponent))
                }

            case 0x1D02:
                identification = .accepted
                Log.ok("rx 0x1D02 IdentificationAccepted")
                identificationFinished.raise((true, ""))

            case 0x1D03:
                identification = .rejected
                let detail = describe(parameters)
                Log.error("rx 0x1D03 IdentificationRejected, offending parameters: \(detail)\(hint(parameters))")
                identificationFinished.raise((false, detail))

            case 0xAA00:
                if let signer {
                    Log.step("rx 0xAA00 RequestAuthenticationCertificate → tx 0xAA01 (\(signer.certificate.count) bytes)")
                    link.send(0xAA01, Csm.param(0, signer.certificate))
                } else {
                    Log.warn("rx 0xAA00 RequestAuthenticationCertificate, but no identity was given")
                }

            case 0xAA02:
                let challenge = parameters[0]
                if signer == nil {
                    Log.warn("rx 0xAA02 challenge, but no identity was given; authentication cannot succeed")
                } else if challenge == nil || challenge!.isEmpty {
                    Log.error("rx 0xAA02 without a challenge in parameter 0")
                } else {
                    let signature = try signer!.signChallenge(challenge!)
                    Log.step("rx 0xAA02 challenge (\(challenge!.count) B) → tx 0xAA03 signature (\(signature.count) B)")
                    link.send(0xAA03, Csm.param(0, signature))
                }

            case 0xAA04:
                authenticationFailed = true
                Log.error("rx 0xAA04 AuthenticationFailed: the phone rejected the certificate or the signature")

            case 0xAA05:
                authenticated = true
                Log.ok("rx 0xAA05 AuthenticationSucceeded")

            case 0xFFFA:
                let parsed = parseSubscription(parameters)
                stateGate.lock()
                subscription = parsed
                lastSent.removeAll()
                subscribed = true
                stateGate.unlock()
                Log.ok("rx 0xFFFA StartLocationInformation, \(describe(parsed))")
                Log.info("0xFFFA raw parameters: \(describeRaw(parameters))")
                startTimer()

            case 0xFFFC:
                stateGate.lock()
                subscribed = false
                subscription = nil
                stateGate.unlock()
                Log.info("rx 0xFFFC StopLocationInformation")
                stopTimer()

            case 0xEA00, 0xEA01:
                Log.trace("rx 0x\(hex4(message.messageId)) external accessory protocol session (ignored)")

            default:
                Log.trace("rx 0x\(hex4(message.messageId)) parameters=[\(describe(parameters))]")
            }
        } catch {
            Log.error("handling 0x\(hex4(message.messageId)) failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Timer

    private func startTimer() {
        let state = target.snapshot()
        let interval = plannedInterval()

        stateGate.lock()
        let wasActive = timerActive
        timerActive = true
        stateGate.unlock()

        if !wasActive {
            if state.mode == .path {
                if state.pathTimed {
                    Log.info("streaming \(interval) ms NMEA along \(state.routePoints) points " +
                             "(\(Nmea.fixed(state.routeLengthMeters / 1000, 2)) km over \(hms(state.pathDurationSeconds)) of GPX time)")
                } else {
                    Log.info("streaming \(interval) ms NMEA along \(state.routePoints) points " +
                             "(\(Nmea.fixed(state.routeLengthMeters / 1000, 2)) km at \(Nmea.fixed(state.pathSpeedMps * 3.6, 1)) km/h)")
                }
            } else {
                Log.info("streaming \(interval) ms NMEA for \(Nmea.fixed(state.latitude, 6)),\(Nmea.fixed(state.longitude, 6))")
            }
        }

        // A repeated 0xFFFA restarts the cadence right away.
        scheduleNow()
    }

    private func stopTimer() {
        stateGate.lock()
        timerActive = false
        scheduled?.cancel()
        scheduled = nil
        stateGate.unlock()
    }

    private func scheduleNow() {
        stateGate.lock()
        defer { stateGate.unlock() }
        scheduleLocked(0)
    }

    /// One pending push at a time, like a one-shot timer that is re-armed.
    private func scheduleLocked(_ delayMs: Int) {
        guard timerActive, !disposed else { return }
        scheduled?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.push() }
        scheduled = work
        timerQueue.asyncAfter(deadline: .now() + .milliseconds(max(0, delayMs)), execute: work)
    }

    private func push() {
        defer { reschedule() }

        if isDisposed || link.linkState != .normal {
            return
        }

        let subscribedNow = isSubscribed
        guard subscribedNow else { return }

        let fix = target.next()
        let motion = motionFor(fix)
        var encodedPoint: GeoPoint?
        let nmea = Nmea.encode(
            latitude: fix.latitude,
            longitude: fix.longitude,
            altitudeMeters: fix.altitudeMeters,
            bearingDegrees: motion.bearing,
            speedMetersPerSecond: motion.speed,
            accuracyMeters: fix.accuracyMeters,
            quality: fix.quality,
            satellites: fix.satellites,
            utc: clock(), encodedPoint: { encodedPoint = $0 }
        )

        let now = Monotonic.millis()
        var parameters: [Bytes] = []
        var sent: [Int] = []

        stateGate.lock()
        let current = subscription
        for sentence in nmea.components(separatedBy: "\r\n") where !sentence.isEmpty {
            let id = LocationSession.sentenceId(sentence)
            if let current, !current.sentences.isEmpty, !current.sentences.contains(id) { continue }
            if !dueLocked(current, id, now) { continue }
            parameters.append(Csm.param(0, (sentence + "\r\n").nullTerminated))
            sent.append(id)
        }
        stateGate.unlock()

        guard !parameters.isEmpty else { return }

        link.send(0xFFFB, parameters: parameters) { [sentPosition, encodedPoint] in
            if let encodedPoint { sentPosition.record(encodedPoint) }
        }

        stateGate.lock()
        for id in sent { lastSent[id] = now }
        // Only RMC carries speed and course, so the jump marker is consumed when RMC goes out.
        if sent.contains(2) {
            lastFixLatitude = fix.latitude
            lastFixLongitude = fix.longitude
            hasLastFix = true
        }
        pushedCount += 1
        let count = pushedCount
        stateGate.unlock()

        if count == 1 || count % 30 == 0 {
            Log.trace("tx 0xFFFB #\(count) \(parameters.count) sentence(s), first: \(nmea.components(separatedBy: "\r\n").first ?? "")")
        }
    }

    private func reschedule() {
        stateGate.lock()
        defer { stateGate.unlock() }
        guard timerActive, !disposed else { return }
        scheduleLocked(nextDelayLocked())
    }

    private var isDisposed: Bool {
        stateGate.lock()
        defer { stateGate.unlock() }
        return disposed
    }

    /// A 1000 km jump with GPRMC speed 0 is a contradiction, and a receiver is likely to throw the
    /// fix away. On the frame that jumps, report a cruise speed and the bearing towards the new
    /// point; the next frame falls back to the target's own speed (usually 0).
    private func motionFor(_ fix: LocationFix) -> (speed: Double?, bearing: Double?) {
        stateGate.lock()
        let hasFix = hasLastFix
        let fromLatitude = lastFixLatitude
        let fromLongitude = lastFixLongitude
        stateGate.unlock()

        guard hasFix else { return (fix.speedMetersPerSecond, fix.bearingDegrees) }

        let from = GeoPoint(fromLatitude, fromLongitude)
        let to = GeoPoint(fix.latitude, fix.longitude)
        let distance = Geo.distance(from, to)
        guard distance >= LocationSession.jumpThresholdMeters else {
            return (fix.speedMetersPerSecond, fix.bearingDegrees)
        }

        let bearing = Geo.bearing(from, to)
        Log.info(L10n.text("位置跳变 \(Nmea.fixed(distance / 1000, 1)) km，该帧按 ") +
                 "\(Nmea.fixed(LocationSession.jumpSpeedMetresPerSecond, 0)) m/s、" +
                 L10n.text("航向 \(Nmea.fixed(bearing, 0))° 上报"))
        return (LocationSession.jumpSpeedMetresPerSecond, bearing)
    }

    // MARK: - Subscription

    /// A sentence is due when its own period elapsed; the device period wins when it asked for one.
    private func dueLocked(_ subscription: Subscription?, _ sentenceId: Int, _ now: Int64) -> Bool {
        guard let last = lastSent[sentenceId] else { return true }
        return now - last >= Int64(effectiveIntervalLocked(subscription, sentenceId))
    }

    private func effectiveIntervalLocked(_ subscription: Subscription?, _ sentenceId: Int) -> Int {
        if let requested = subscription?.requestedMs[sentenceId], requested > 0 { return requested }
        return intervalMs
    }

    /// Logging only: the cadence the device asked for, or our own interval.
    private func plannedInterval() -> Int {
        stateGate.lock()
        defer { stateGate.unlock() }
        return plannedIntervalLocked()
    }

    private func plannedIntervalLocked() -> Int {
        guard let current = subscription else { return intervalMs }
        let intervals = trackedSentencesLocked(current).map { effectiveIntervalLocked(current, $0) }
        return intervals.min() ?? intervalMs
    }

    /// Wake up exactly when the next sentence is due.
    private func nextDelayLocked() -> Int {
        guard let current = subscription else { return intervalMs }
        let now = Monotonic.millis()
        var soonest: Int?
        for id in trackedSentencesLocked(current) {
            let interval = effectiveIntervalLocked(current, id)
            let elapsed = lastSent[id].map { Int(now - $0) } ?? interval
            let remaining = interval - elapsed
            soonest = soonest.map { min($0, remaining) } ?? remaining
        }
        guard let soonest else { return intervalMs }
        return max(10, soonest)
    }

    private func trackedSentencesLocked(_ subscription: Subscription) -> [Int] {
        subscription.sentences.isEmpty ? [1, 2] : subscription.sentences.sorted()
    }

    private func parseSubscription(_ parameters: [Int: Bytes]) -> Subscription {
        var sentences: Set<Int> = []
        var periods: [Int: Int] = [:]

        for (id, data) in parameters {
            if (id == 1 || id == 2) && data.isEmpty {
                sentences.insert(id)
            } else if (id == 0x8001 || id == 0x8002) && data.count == 4 {
                let milliseconds = data.u32(0)
                if milliseconds > 0 { periods[id - 0x8000] = milliseconds }
            }
        }

        return Subscription(sentences: sentences, requestedMs: periods)
    }

    private func describe(_ parameters: [Int: Bytes]) -> String {
        parameters.keys.sorted().map { "\($0):\(parameters[$0]?.count ?? 0)B" }.joined(separator: ", ")
    }

    /// Every parameter the phone actually sent, including ids the parser does not know.
    private func describeRaw(_ parameters: [Int: Bytes]) -> String {
        if parameters.isEmpty { return "none" }
        return parameters.keys.sorted().map { key -> String in
            let value = parameters[key] ?? []
            if (key == 0x8001 || key == 0x8002) && value.count == 4 {
                return "0x\(hex4(key))=\(value.u32(0))ms"
            }
            if value.isEmpty { return "0x\(hex4(key))(empty)" }
            return "0x\(hex4(key))(\(value.count)B)"
        }.joined(separator: ", ")
    }

    private func describe(_ subscription: Subscription) -> String {
        let known: [(Int, String)] = [(1, "gga"), (2, "rmc")]
        let sentences = subscription.sentences.isEmpty
            ? "all"
            : known.filter { subscription.sentences.contains($0.0) }.map(\.1).joined(separator: ",")
        let periods = subscription.requestedMs.isEmpty
            ? "none"
            : known.filter { subscription.requestedMs[$0.0] != nil }
                .map { "\($0.1) \(subscription.requestedMs[$0.0] ?? 0)ms" }
                .joined(separator: ",")
        return "sentences=[\(sentences)], requested=[\(periods)], sending every \(plannedInterval()) ms"
    }

    private static func sentenceId(_ sentence: String) -> Int {
        if sentence.hasPrefix("$GPGGA") || sentence.hasPrefix("$GNGGA") { return 1 }
        if sentence.hasPrefix("$GPRMC") || sentence.hasPrefix("$GNRMC") { return 2 }
        return 0
    }

    /// Maps the parameter ids iOS quotes in 0x1D03 to the thing that is usually wrong.
    private func hint(_ parameters: [Int: Bytes]) -> String {
        var hints: [String] = []
        if parameters[6] != nil { hints.append("6 = declared messages sent, iOS refuses one of them") }
        if parameters[7] != nil { hints.append("7 = declared messages received, iOS refuses one of them") }
        if parameters[16] != nil { hints.append("16 = USB transport component was missing or malformed") }
        if parameters[17] != nil { hints.append("17 = Bluetooth transport component was missing or malformed") }
        if parameters[22] != nil { hints.append("22 = location component, check the nested parameters") }
        if parameters[24] != nil { hints.append("24 = Wi-Fi transport component") }
        return hints.isEmpty ? "" : " (" + hints.joined(separator: "; ") + ")"
    }

    private func hex4(_ value: Int) -> String {
        String(format: "%04X", value)
    }

    private func hms(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
    }

    /// The three-step exit the desktop build uses: degrade, void, then reset the link.
    func performTeardown() {
        let state = target.snapshot()
        let now = Date()

        let degraded = Nmea.encode(
            latitude: state.resolvedLatitude, longitude: state.resolvedLongitude,
            altitudeMeters: state.resolvedAltitude, bearingDegrees: 0, speedMetersPerSecond: 0,
            accuracyMeters: 175, quality: 1, satellites: state.satellites, utc: now
        )
        sendTeardownFrames(degraded)
        Thread.sleep(forTimeInterval: 0.045)

        let void = Nmea.encode(
            latitude: 0, longitude: 0, altitudeMeters: 0, bearingDegrees: 0, speedMetersPerSecond: 0,
            accuracyMeters: 0.1, quality: 0, satellites: 0, utc: now
        )
        sendTeardownFrames(void)
        Thread.sleep(forTimeInterval: 0.045)
    }

    private func sendTeardownFrames(_ nmea: String) {
        let parameters = nmea.components(separatedBy: "\r\n")
            .filter { !$0.isEmpty }
            .map { Csm.param(0, ($0 + "\r\n").nullTerminated) }
        guard !parameters.isEmpty else { return }
        link.sendOnce(0xFFFB, parameters: parameters)
    }

    func close() {
        stateGate.lock()
        if disposed {
            stateGate.unlock()
            return
        }
        disposed = true
        timerActive = false
        scheduled?.cancel()
        scheduled = nil
        stateGate.unlock()

        if let csmToken {
            link.csmReceived.remove(csmToken)
            self.csmToken = nil
        }
    }
}

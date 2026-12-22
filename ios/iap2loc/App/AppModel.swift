import Foundation
import Combine
import CoreLocation
import UIKit
import MapKit

struct RoadRoutePlan {
    let waypoints: [GeoPoint]
    let transportType: MKDirectionsTransportType
    init(points: [GeoPoint], profile: PathSpeedProfile, speedKmh: Double) {
        let endpoints = points.count >= 2 ? [points[0], points[points.count - 1]] : points
        var distinct: [GeoPoint] = []
        for point in endpoints {
            if let last = distinct.last, Geo.distance(last, point) < 0.5 { continue }
            distinct.append(point)
        }
        waypoints = distinct
        let longTrip = points.first.flatMap { start in points.last.map { Geo.distance(start, $0) > 2000 } } ?? false
        let walking = profile == .walking || (profile == .custom && speedKmh <= 10)
        transportType = !longTrip && walking ? .walking : .automobile
    }
}

struct SessionSnapshot: Identifiable, Equatable {
    var id: String
    var label: String
    var stage: SessionStage
    var link: String
    var sent: Int
    var sentPosition: LocationSession.SentPosition?
    var error: String?
    var hasIdentity: Bool
    var identification: IdentificationState?
    var authenticationFailed: Bool
    var subscribed: Bool
    var authenticated: Bool

    init(id: String, label: String, stage: SessionStage, link: String, sent: Int, error: String?,
         hasIdentity: Bool, identification: IdentificationState?, authenticationFailed: Bool,
         subscribed: Bool, authenticated: Bool) {
        self.id = id
        self.label = label
        self.stage = stage
        self.link = link
        self.sent = sent
        self.error = error
        self.hasIdentity = hasIdentity
        self.identification = identification
        self.authenticationFailed = authenticationFailed
        self.subscribed = subscribed
        self.authenticated = authenticated
    }

    init(_ session: RunSession) {
        self.init(id: session.id, label: session.label, stage: session.stage, link: session.linkState,
                  sent: session.sent, error: session.lastError, hasIdentity: session.hasIdentity,
                  identification: session.identification, authenticationFailed: session.authenticationFailed,
                  subscribed: session.subscribed, authenticated: session.authenticated)
        sentPosition = session.sentPosition
    }
}

/// Link status can wait for a transport write's lock. Never sample it on the UI thread,
/// and allow only one pending read so a slow endpoint cannot build a polling backlog.
@MainActor
final class SessionSnapshotSampler {
    private let queue = DispatchQueue(label: "iap2.ui-session-snapshots", qos: .utility)
    private let read: () -> [SessionSnapshot]
    private var pending = false

    init(read: @escaping () -> [SessionSnapshot]) { self.read = read }

    func sample(completion: @escaping ([SessionSnapshot]) -> Void) {
        guard !pending else { return }
        pending = true
        queue.async { [read] in
            let snapshots = read()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                completion(snapshots)
            }
        }
    }
}

/// What the editor shows. Text fields keep strings so a half-typed number never moves the target.
struct TargetDraft {
    var mode: TargetMode = .point
    var latitude = "31.2304"
    var longitude = "121.4737"
    var altitude = ""
    var accuracy = ""
    var speed = ""
    var bearing = ""
    var jitter = "0"
    var jitterAccuracy = false
    var accuracyMin = "3"
    var accuracyMax = "12"
    var jitterAltitude = false
    var altitudeMin = "5"
    var altitudeMax = "20"
    var quality = 1
    var satellites = 8
    var rate = 250
    var pathSpeedKmh = "5"
    var pathLoop = true
    var pathRealism = false
    var speedJitterKmh = "0"

    init() {}

    init(from state: TargetState, rate: Int) {
        mode = state.mode
        latitude = String(format: "%.6f", state.latitude)
        longitude = String(format: "%.6f", state.longitude)
        altitude = state.altitude.map { String(format: "%.1f", $0) } ?? "0.0"
        accuracy = state.accuracy.map { String(format: "%.1f", $0) } ?? ""
        speed = state.speed.map { String(format: "%.2f", $0) } ?? ""
        bearing = state.bearing.map { String(format: "%.1f", $0) } ?? ""
        jitter = String(format: "%.0f", state.jitterMeters)
        jitterAccuracy = state.jitterAccuracy
        accuracyMin = String(format: "%.1f", state.accuracyMin)
        accuracyMax = String(format: "%.1f", state.accuracyMax)
        jitterAltitude = state.jitterAltitude
        altitudeMin = String(format: "%.1f", state.altitudeMin)
        altitudeMax = String(format: "%.1f", state.altitudeMax)
        quality = state.quality
        satellites = state.satellites
        self.rate = rate
        pathSpeedKmh = String(format: "%.1f", state.pathSpeedMps * 3.6)
        pathLoop = state.pathLoop
        pathRealism = state.pathRealism
        speedJitterKmh = String(format: "%.1f", state.pathSpeedJitterMps * 3.6)
    }
}

/// The process-wide model: owns the config, the session manager and every piece of UI state the
/// screens share. Everything here is touched on the main thread.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let settings: AppSettings
    let identity: IdentityStore
    let config: AppConfig
    let manager: SessionManager
    let reporter: LocationReporter
    /// Owns the virtual accessory lifecycle. The UI only ever asks it to start or stop a location.
    let statusStore = LocationStatusStore()
    private let liveActivity = LocationLiveActivityController()
    lazy var locationRefresh = LocationRefreshController(model: self)
    private var activitySession = UUID().uuidString
    @Published var showActivitySpeed = false
    var currentRefreshURL: URL? {
        guard locationStatus == .ineffective, hasRunningSession, !locationRefresh.state.phase.isActive else { return nil }
        return URL(string: "iap2loc://refresh/" + activitySession)
    }

    func handleRouteLink(_ url: URL) {
        guard hasRunningSession, draft.mode == .path, locationStatus == .effective,
              url.pathComponents.dropFirst().first == activitySession else { return }
        if url.host == "speed" {
            if ["plus", "minus"].contains(url.lastPathComponent) {
                adjustActivitySpeed(session: activitySession, increase: url.lastPathComponent == "plus")
            } else { showActivitySpeed = true }
        } else if url.host == "playback", ["pause", "resume"].contains(url.lastPathComponent),
                  pathMovementPaused != (url.lastPathComponent == "pause") {
            togglePathMovement()
        }
    }

    private var openingRefreshLink = false

    func handleRefreshLink(_ url: URL) async {
        guard !openingRefreshLink, url.lastPathComponent == activitySession else { return }
        openingRefreshLink = true
        defer { openingRefreshLink = false }
        // A widget URL can arrive before scenePhase and the key window become active.
        // Do not enter the refresh state until PiP can attach its source.
        Log.info("PiP refresh link received, foreground=\(sceneActive)")
        let ready = await Self.waitForRefreshWindow {
            self.sceneActive && UIApplication.shared.applicationState == .active && RefreshVideo.activeWindow != nil
        }
        guard ready else {
            Log.warn("PiP refresh link: foreground window unavailable")
            return
        }
        updateLocationStatus()
        guard currentRefreshURL == url else {
            Log.info("PiP refresh link no longer applicable: \(locationStatus.rawValue)")
            return
        }
        await locationRefresh.start(promptURL: url)
    }

    static func waitForRefreshWindow(attempts: Int = 100, ready: () -> Bool) async -> Bool {
        for _ in 0..<attempts {
            guard !Task.isCancelled else { return false }
            if ready() { return true }
            do { try await Task.sleep(nanoseconds: 30_000_000) }
            catch { return false }
        }
        return false
    }

    private var activitySnapshot: LocationStatusSnapshot {
        var snapshot = statusStore.snapshot
        snapshot.refreshURL = currentRefreshURL
        snapshot.refreshing = locationRefresh.state.phase.isActive
        if snapshot.status == .effective {
            if draft.mode == .path {
                let fraction = target.routeLengthMeters > 0 ? target.pathTravelledMeters / target.routeLengthMeters : 0
                let speed = target.pathTimed ? (sentFrame?.speedMps ?? 0) * 3.6 : (Double(draft.pathSpeedKmh) ?? 0)
                let range = pathSpeedProfile.range
                snapshot.route = .init(progress: Int((min(1, max(0, fraction)) * 100).rounded()),
                                       arrival: pathArrivalText,
                                       speedKmh: Int(speed.rounded()),
                                       paused: pathMovementPaused, session: activitySession,
                                       canDecrease: !target.pathTimed && speed > range.lowerBound,
                                       canIncrease: !target.pathTimed && speed < range.upperBound)
            } else if let point = sentPoint {
                snapshot.accuracy = sentFrame?.accuracy
                snapshot.altitude = sentFrame?.altitude
                snapshot.pointName = Self.activityPointName(targetName)
                snapshot.coordinates = Self.activityCoordinates(point)
            }
        }
        return snapshot
    }

    static func activityPointName(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return String(name.prefix(100))
    }

    static func activityCoordinates(_ point: GeoPoint) -> String {
        String(format: "%.2f, %.2f", point.latitude, point.longitude)
    }

    static func activitySpeed(_ speed: Double, increase: Bool, range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, speed + (increase ? 5 : -5)))
    }

    private func adjustActivitySpeed(session: String, increase: Bool) {
        guard activitySession == session, hasRunningSession,
              locationStatus == .effective, draft.mode == .path, !target.pathTimed,
              let speed = Double(draft.pathSpeedKmh) else { return }
        let range = pathSpeedProfile.range
        let next = Self.activitySpeed(speed, increase: increase, range: range)
        guard next != speed else { return }
        setQuickParameter(\.pathSpeedKmh, value: next)
        updateLocationStatus()
    }

    private func prepareActivitySession() {
        activitySession = UUID().uuidString
        if #available(iOS 17.0, *) {
            RouteSpeedIntent.apply = { [weak self] session, increase in
                self?.adjustActivitySpeed(session: session, increase: increase)
            }
            RoutePlaybackIntent.apply = { [weak self] session, pause in
                guard let self, self.activitySession == session, self.hasRunningSession,
                      self.locationStatus == .effective, self.draft.mode == .path,
                      self.pathMovementPaused != pause else { return }
                self.togglePathMovement()
                self.updateLocationStatus()
            }
        }
    }

    private var connectionBeganAt: Date?
    private var authenticationRejected = false
    private var wasConnected = false
    private var sceneActive = false
    var isSceneActive: Bool { sceneActive }
    let accessory: AccessoryCoordinator

    @Published var draft = TargetDraft()
    @Published var route: [RouteVertex] = [] {
        didSet { cachedMapRoute = nil; cachedPlaybackPath = nil }
    }
    private var cachedMapRoute: [CLLocationCoordinate2D]?
    private var cachedPlaybackPath: RoutePath?
    /// Reproject only after a route edit or coordinate-policy change, never per animation frame.
    var mapRouteCoordinates: [CLLocationCoordinate2D] {
        if let cachedMapRoute { return cachedMapRoute }
        let coordinates = route.map { mapDatum.map($0.point) }
        cachedMapRoute = coordinates
        return coordinates
    }
    @Published var routeDirty = false
    @Published private(set) var pathMovementPaused = false
    @Published private(set) var pathSeeking = false
    private var locationSessionStarted = false
    @Published private(set) var routeUndoCount = 0
    private var routeUndoHistory: [RouteEditSnapshot] = []
    @Published var pathSpeedProfile: PathSpeedProfile = .walking
    private var pathSpeeds: [PathSpeedProfile: Double] = [.walking: 5, .driving: 60]
    private var pointTargetSelected = false
    private var pointTargetName: String?
    private var routeTargetName: String?
    @Published private(set) var fittingRoute = false
    private var directions: MKDirections?
    private var routeRequest = UUID()
    @Published var target: TargetState
    @Published var sessions: [SessionSnapshot] = []
    @Published var favorites: [Favorite] = []
    @Published var showOnboarding = false
    @Published var toast: String?

    /// The place name shown in the control panel; nil means "use the coordinates".
    @Published var targetName: String?
    /// False after "clear target": the map keeps its position but nothing is streamed.
    @Published var targetSelected = false
    /// Bumped when the camera should go back to the target (home fix, search, favorites, button).
    @Published var mapRecenterToken = 0
    @Published private(set) var mapCameraCenter: CLLocationCoordinate2D?
    /// MapKit observations stay separate from CLLocationManager and all streaming state.
    @Published private(set) var mapLocationObservation: MapLocationObservation?
    @Published private(set) var mapDatum = MapDatum() {
        didSet { if oldValue.projection != mapDatum.projection { cachedMapRoute = nil } }
    }
    private var targetCoordinateChangedAt = Date()
    private var mapTargetSelection: NativeMapSelection?
    private var mapRouteSelections: [Int: NativeMapSelection] = [:]

    @Published var endpointAvailable = VirtualAccessory.isAvailable
    @Published var endpointDiagnostics = L10n.text("正在读取端点诊断…")
    @Published var placeQuery = ""
    @Published var places: [Place] = []
    @Published var searching = false
    @Published var searchError: String?

    private var refreshTimer: Timer?
    private lazy var sessionSampler = SessionSnapshotSampler { [manager] in
        manager.list().map(SessionSnapshot.init)
    }
    private var toastWork: DispatchWorkItem?
    private var pendingFavoriteRemoval: (id: String, date: Date)?
    private var homeApplied = false
    private var userMovedTarget = false
    private var awaitingRoutePlace: Place?
    private var awaitingDeviceLocation = false
    private var awaitingDeviceCamera = false
    private var cancellables = Set<AnyCancellable>()

    deinit {
        refreshTimer?.invalidate()
    }

    var hasRunningSession: Bool { locationState == .running }

    /// Lock geometry for the entire requested path session, including retries and teardown.
    var routeEditingLocked: Bool {
        draft.mode == .path && modeSwitchLocked
    }
    var modeSwitchLocked: Bool {
        accessory.isLocationDesired || (locationSessionStarted && locationState == .stopping)
    }

    var pathRemainingSeconds: Double? {
        guard route.count >= 2, target.routeLengthMeters > 0 else { return nil }
        let remaining = max(0, target.routeLengthMeters - target.pathTravelledMeters)
        if remaining < 0.1 { return 0 }
        if target.pathTimed {
            let path = cachedPlaybackPath ?? RoutePath(route)
            cachedPlaybackPath = path
            return max(0, path.durationSeconds - path.time(atDistance: target.pathTravelledMeters))
        }
        // The core correctly reports zero instantaneous speed while awaiting activation.
        // Preview arrival using the configured speed until actual movement begins.
        let speed = shouldAdvancePath ? target.resolvedPathSpeedMps : target.pathSpeedMps
        guard speed.isFinite, speed > 0 else { return nil }
        return remaining / speed
    }

    var pathArrivalText: String {
        if pathMovementPaused { return L10n.text("已暂停") }
        guard let seconds = pathRemainingSeconds else { return "—" }
        if seconds == 0 { return L10n.text("已到达") }
        return Date().addingTimeInterval(seconds).formatted(date: .omitted, time: .shortened)
    }
    @discardableResult private func allowRouteEditing() -> Bool {
        guard !routeEditingLocked else { showToast(L10n.text("请停止定位后再修改路径")); return false }
        return true
    }

    /// The location state the console shows. Kept separate from the accessory state on purpose.
    var locationState: LocationRunState { accessory.location }

    var accessoryState: AccessoryLinkState { accessory.link }

    var accessoryDiagnostic: String? { accessory.diagnostic }

    /// Static point or route origin, independent of playback.
    var targetPoint: GeoPoint {
        GeoPoint(target.resolvedLatitude, target.resolvedLongitude)
    }

    @Published private(set) var sentFrame: Nmea.Frame?
    var sentPoint: GeoPoint? { sentFrame?.point }
    private var sentDistance: Double? {
        guard let sentPoint, let fix = reporter.fix else { return nil }
        return Geo.distance(sentPoint, fix.point)
    }

    /// Compare target and unmodified system observation in the same WGS-84 coordinate space.
    var distanceToDevice: Double? {
        guard targetSelected else { return nil }
        if accessory.isLocationDesired {
            guard reporter.fix?.isFresh(at: Date()) == true else { return nil }
            return sentDistance
        }
        guard let fix = reportedLocation else { return nil }
        return Geo.distance(targetPoint, fix.point)
    }

    func recordMapLocation(_ observation: MapLocationObservation?) {
        if mapLocationObservation != observation { mapLocationObservation = observation }
        refreshMapDatum()
        finishDeviceCameraRequest()
    }

    private func refreshMapDatum() {
        let system = reporter.fix
        let stationarySince: Date? = target.mode == .point && hasRunningSession &&
            system.map { Geo.distance(targetPoint, $0.point) <= 2 } == true ? targetCoordinateChangedAt : nil
        var verified = mapDatum
        let changed: Bool
        if let map = mapLocationObservation?.fix,
           let pair = MapDatum.matchingSystemFix(in: reporter.history.fixes, for: map) {
            changed = verified.observe(system: pair.fix, map: map, stationarySystemSince: pair.stationarySince)
        } else {
            changed = verified.observe(system: system, map: mapLocationObservation?.fix,
                                       stationaryTargetSince: stationarySince)
        }
        if changed { applyVerifiedMapDatum(verified) }
    }

    func applyVerifiedMapDatum(_ verified: MapDatum) {
        guard verified.confirmedProjection != nil, verified != mapDatum else { return }
        let previous = mapDatum
        mapDatum = verified
        places = []
        Log.info(L10n.text("地图坐标验证：\(verified.projection.rawValue)"))
        // Only unverified taps need correction. A later map-plane change must never
        // reinterpret old native coordinates or issue a new WGS-84 accessory target.
        guard previous.confirmedProjection == nil else { return }
        defer {
            mapTargetSelection = nil
            mapRouteSelections.removeAll()
            for index in routeUndoHistory.indices { routeUndoHistory[index].selections.removeAll() }
        }
        guard previous.projection != verified.projection else { return }

        // Undo restores stored WGS-84 vertices. Correct pre-verification history once too.
        for index in routeUndoHistory.indices {
            let selections = routeUndoHistory[index].selections
            for (vertex, selection) in selections {
                guard routeUndoHistory[index].vertices.indices.contains(vertex),
                      routeUndoHistory[index].vertices[vertex].point == selection.applied else { continue }
                routeUndoHistory[index].vertices[vertex].point = selection.resolved(in: verified)
            }
        }

        // Preserve the physical place of native selections made before validation. Explicit
        // WGS-84/device inputs have no native reference and are never rewritten here.
        var rebased = false
        if let selection = mapTargetSelection, pointTargetSelected,
           Double(draft.latitude) == selection.applied.latitude,
           Double(draft.longitude) == selection.applied.longitude {
            let point = selection.resolved(in: verified)
            draft.latitude = String(format: "%.8f", point.latitude)
            draft.longitude = String(format: "%.8f", point.longitude)
            rebased = true
        }
        for (index, selection) in mapRouteSelections {
            guard route.indices.contains(index), route[index].point == selection.applied else { continue }
            let point = selection.resolved(in: verified)
            route[index].point = point
            routeDirty = true
            rebased = true
        }
        if rebased {
            let pendingDeviceFix = awaitingDeviceLocation
            let pendingCamera = awaitingDeviceCamera
            applyDraft(quiet: true)
            awaitingDeviceLocation = pendingDeviceFix
            awaitingDeviceCamera = pendingCamera
        }
    }

    var identityWarning: String? { identity.warning }

    var locationStatus: LocationStatus { statusStore.snapshot.status }
    var reportedLocation: ReportedLocation? {
        guard let fix = reporter.fix, fix.isVisible(at: Date()) else { return nil }
        return fix
    }
    var systemLocationFromAccessory: Bool {
        guard let fix = reporter.fix, fix.isFresh(at: Date()) else { return false }
        return fix.producedByAccessory == true
    }
    var verificationText: String {
        systemLocationFromAccessory ? L10n.text("来自配件") : L10n.text("其他来源")
    }

    init(documentsDirectory: URL? = nil, appSettings: AppSettings? = nil, startServices: Bool = true,
         accessoryCoordinator: AccessoryCoordinator? = nil) {
        let documents = documentsDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())

        let settings = appSettings ?? AppSettings()
        let config = AppConfig.load(documents.appendingPathComponent("iap2loc.json"))
        let identity = IdentityStore(directory: documents.appendingPathComponent("identity", isDirectory: true))

        self.settings = settings
        self.config = config
        self.identity = identity
        self.manager = SessionManager(latitude: 31.2304, longitude: 121.4737, config: config)
        self.reporter = LocationReporter()
        if let accessoryCoordinator { self.accessory = accessoryCoordinator }
        else {
            self.accessory = AccessoryCoordinator(manager: manager, settings: settings,
                reporter: reporter, profile: { config.effectiveProfile })
        }
        self.target = manager.target.snapshot()
        self.favorites = config.favoritesSnapshot

        IdentitySource.provider = identity
        IdentitySource.prime()

        draft = TargetDraft(from: target, rate: settings.defaultRate)

        // The console shows the location state; the coordinator publishes the accessory state, so
        // forward its changes instead of polling it into a second copy.
        for publisher in [settings.objectWillChange.eraseToAnyPublisher(),
                          identity.objectWillChange.eraseToAnyPublisher()] {
            publisher.receive(on: RunLoop.main).sink { [weak self] _ in
                self?.refreshMapDatum()
                self?.updateLocationStatus()
                self?.objectWillChange.send()
            }.store(in: &cancellables)
        }
        // One Core Location callback writes several @Published fields. Its history still records
        // every raw fix immediately; only the redundant UI notifications are coalesced.
        reporter.objectWillChange.debounce(for: .milliseconds(16), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshMapDatum()
                self?.updateLocationStatus()
                self?.objectWillChange.send()
            }.store(in: &cancellables)
        accessory.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.updateLocationStatus()
        }.store(in: &cancellables)
        statusStore.$snapshot.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
        }.store(in: &cancellables)

        settings.$liveActivities.dropFirst().receive(on: RunLoop.main).sink { [weak self] enabled in
            guard let self else { return }
            if enabled {
                self.liveActivity.begin(self.activitySnapshot, desired: self.accessory.isLocationDesired,
                                        enabled: enabled, foreground: self.sceneActive)
            }
        }.store(in: &cancellables)

        settings.$keepAlive.dropFirst().sink { [weak self] enabled in
            guard let self else { return }
            if enabled && self.accessory.isLocationDesired { self.reporter.start() }
            if !enabled { self.reporter.stop() }
        }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.stopLocation() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if !self.sceneActive { self.setSceneActive(true) }
                else { self.ensureLiveActivity() }
            }
            .store(in: &cancellables)

        // The virtual endpoint never declares a Bluetooth transport, so the reported adapter address
        // is meaningless here: keep it out of the profile and out of iap2loc.json.
        config.useAdapterOverride = false
        config.prepareForRun(localAdapter: nil)
        showOnboarding = !settings.onboardingDone

        // Resolve the private client off the main thread: sharedClient opens the XPC connection.
        if startServices {
            DispatchQueue.global(qos: .utility).async { VirtualAccessory.warmUp() }
            loadEndpointDiagnostics()
        }

        Log.info(L10n.text("iap2loc iOS \(Self.version) 启动"))
        Log.info(L10n.text("虚拟配件端点：\(endpointAvailable ? L10n.text("可用") : L10n.text("不可用（\(VirtualAccessory.loadError ?? L10n.text("未知原因"))）"))"))
        updateLocationStatus()
        if startServices { startRefresh() }

    }

    static var version: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "IAP2LocDisplayVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(version) (\(build))"
    }

    // MARK: - Polling

    private func startRefresh() {
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func refresh() {
        let nextTarget = manager.target.snapshot()
        if nextTarget != target { target = nextTarget }
        sessionSampler.sample { [weak self] nextSessions in
            guard let self else { return }
            // A stop/reconnect may have replaced the sampled sessions while their reads waited.
            guard self.manager.list().map(\.id) == nextSessions.map(\.id) else { return }
            if nextSessions != self.sessions { self.sessions = nextSessions }
            self.accessory.refresh(snapshots: nextSessions)
            self.updateLocationStatus()
        }
        refreshMapDatum()
        finishDeviceCameraRequest()

        if let place = awaitingRoutePlace, reportedLocation != nil {
            awaitingRoutePlace = nil
            routeFromCurrentLocation(to: place)
        } else if awaitingRoutePlace != nil, let detail = reporter.detail {
            awaitingRoutePlace = nil
            showToast(detail)
        }

        if awaitingDeviceLocation, let fix = reportedLocation {
            let location = CLLocation(latitude: fix.latitude, longitude: fix.longitude)
            awaitingDeviceLocation = false
            let point = MapDatum.wgs(fromDevice: location)
            setPoint(latitude: point.latitude, longitude: point.longitude, name: L10n.text("当前位置"))
            recenterOnTarget()
        } else if awaitingDeviceLocation, let detail = reporter.detail {
            awaitingDeviceLocation = false
            showToast(detail)
        }

        // The first fix positions the camera only; selecting a target is always explicit.
        if !homeApplied, !userMovedTarget, let fix = reportedLocation {
            let location = CLLocation(latitude: fix.latitude, longitude: fix.longitude)
            homeApplied = true
            let home = MapDatum.wgs(fromDevice: location)
            mapCameraCenter = mapDatum.map(home)
            mapRecenterToken += 1
        }

        updateLocationStatus()
    }

    func updateLocationStatus() {
        if !accessory.isLocationDesired && locationState != .stopping { locationSessionStarted = false }
        let connected = accessoryState.isReady && accessory.isLocationDesired
        if connected && !wasConnected { connectionBeganAt = Date() }
        if !connected { connectionBeganAt = nil }
        wasConnected = connected
        if case .failed = accessory.location, case .failed = accessory.link,
           sessions.contains(where: { $0.authenticationFailed }) { authenticationRejected = true }
        let written = connected ? sessions.first?.sentPosition?.frame : nil
        if written != sentFrame { sentFrame = written }
        statusStore.update(LocationStatusInput(credentialsValid: identity.hasValidCredentials(),
                         authenticationRejected: authenticationRejected, connected: connected,
                         running: locationState == .running, fix: reporter.fix, connectionBeganAt: connectionBeganAt,
                         distanceMeters: sentDistance, radiusMeters: written?.adoptionRadius(isRoute: draft.mode == .path)))
        manager.target.setPathActive(shouldAdvancePath)
        liveActivity.synchronize(activitySnapshot, desired: accessory.isLocationDesired,
                                 enabled: settings.liveActivities, foreground: sceneActive)
    }

    func ensureLiveActivity() {
        liveActivity.begin(activitySnapshot, desired: accessory.isLocationDesired,
                           enabled: settings.liveActivities, foreground: sceneActive)
    }

    func ensureActivityForRefresh() {
        ensureLiveActivity()
    }

    func refreshLocalizedPresentation() {
        liveActivity.synchronize(activitySnapshot, desired: accessory.isLocationDesired,
                                 enabled: settings.liveActivities, foreground: sceneActive)
    }

    func setSceneActive(_ active: Bool) {
        sceneActive = active
        locationRefresh.setForeground(active)
        reporter.setForegroundMonitoring(active)
        if active { identity.refresh() }
        updateLocationStatus()
        if active { ensureLiveActivity() }
    }

    // MARK: - Location lifecycle

    var shouldAdvancePath: Bool {
        draft.mode == .path && targetSelected && accessory.isLocationDesired &&
            locationState == .running && locationStatus == .effective && !pathMovementPaused && !pathSeeking
    }

    func togglePathMovement() {
        guard draft.mode == .path else { return }
        pathMovementPaused.toggle()
        manager.target.setPathActive(shouldAdvancePath)
        showToast(pathMovementPaused ? L10n.text("移动已暂停，定位保持运行") : L10n.text("移动已继续；定位生效后前进"))
    }

    func startLocation() {
        guard !accessory.isLocationDesired else { return }
        guard draft.mode != .path || route.count >= 2 else { showToast(L10n.text("请至少选择两个路径点")); return }
        guard targetSelected else {
            showToast(L10n.text("请先在地图上选择目标位置"))
            return
        }
        pathMovementPaused = false
        authenticationRejected = false
        if endpointAvailable && reporter.status == .notDetermined { reporter.requestPermission() }
        connectionBeganAt = nil
        wasConnected = false
        invalidateRouteRequest()
        if draft.mode == .point { manager.target.rerollPointOffset(); target = manager.target.snapshot() }
        prepareActivitySession()
        accessory.startLocation(rate: draft.rate)
        locationSessionStarted = accessory.isLocationDesired
        updateLocationStatus()
        liveActivity.begin(activitySnapshot, desired: accessory.isLocationDesired, enabled: settings.liveActivities, foreground: sceneActive)
        refreshLater()
    }

    func stopLocation() {
        activitySession = UUID().uuidString
        showActivitySpeed = false
        accessory.stopLocation()
        if locationRefresh.state.phase.isActive { locationRefresh.cancel() }
        updateLocationStatus()
        refreshLater()
    }

    func stopLocationAndWait() async {
        activitySession = UUID().uuidString
        showActivitySpeed = false
        if locationRefresh.state.phase.isActive { locationRefresh.cancel() }
        await withCheckedContinuation { continuation in
            accessory.stopLocation {
                continuation.resume()
            }
        }
        updateLocationStatus()
        await liveActivity.flush()
        refreshLater()
    }

    func retryAccessory() {
        guard draft.mode != .path || route.count >= 2 else { showToast(L10n.text("请至少选择两个路径点")); return }
        guard targetSelected else { showToast(L10n.text("请先在地图上选择目标位置")); return }
        authenticationRejected = false
        invalidateRouteRequest()
        if draft.mode == .point && !accessory.isLocationDesired {
            manager.target.rerollPointOffset(); target = manager.target.snapshot()
        }
        if !accessory.isLocationDesired { prepareActivitySession() }
        accessory.retryNow(rate: draft.rate)
        locationSessionStarted = accessory.isLocationDesired
        updateLocationStatus()
        liveActivity.begin(activitySnapshot, desired: accessory.isLocationDesired, enabled: settings.liveActivities, foreground: sceneActive)
        refreshLater()
    }

    func resumeIfNeeded() {
        accessory.resumeIfNeeded()
    }

    private func refreshLater() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            await MainActor.run { self?.refresh() }
        }
    }

    func rotateIdentity() {
        let profile = manager.rotateIdentity(localAdapter: nil)
        accessory.restartAfterIdentityChange()
        Log.ok(L10n.text("配件身份已更换：\(profile.serial)"))
        showToast(L10n.text("已更换配件身份：\(profile.serial)"))
    }

    var profile: AccessoryProfile { config.effectiveProfile }

    // MARK: - Target

    @discardableResult
    func applyDraft(quiet: Bool = false) -> Bool {
        guard let latitude = Double(draft.latitude), let longitude = Double(draft.longitude),
              abs(latitude) <= 90, abs(longitude) <= 180 else {
            if !quiet { showToast(L10n.text("经纬度格式不正确")) }
            return false
        }

        if let selection = mapTargetSelection,
           latitude != selection.applied.latitude || longitude != selection.applied.longitude {
            mapTargetSelection = nil
        }

        // An explicit edit supersedes an outstanding "use current location" request.
        awaitingDeviceLocation = false
        awaitingDeviceCamera = false
        var update = TargetUpdate()
        update.mode = draft.mode
        // Manual fields are WGS-84; conversion only occurs at native map boundaries.
        let point = GeoPoint(latitude, longitude)
        update.latitude = point.latitude
        update.longitude = point.longitude
        update.altitude = optional(draft.altitude) ?? 0
        update.accuracy = optional(draft.accuracy)
        update.clearAccuracy = accuracyIsAutomatic
        update.speed = optional(draft.speed)
        update.bearing = optional(draft.bearing)
        update.jitterMeters = optional(draft.jitter) ?? 0
        update.jitterAccuracy = draft.jitterAccuracy
        update.accuracyMin = optional(draft.accuracyMin) ?? 3
        update.accuracyMax = optional(draft.accuracyMax) ?? 12
        update.quality = draft.quality
        update.satellites = draft.satellites
        update.jitterAltitude = draft.jitterAltitude
        update.altitudeMin = optional(draft.altitudeMin) ?? 5
        update.altitudeMax = optional(draft.altitudeMax) ?? 20
        let pathSpeed = min(500, max(0, optional(draft.pathSpeedKmh) ?? 5))
        if !pathSpeedProfile.range.contains(pathSpeed) { pathSpeedProfile = .custom }
        update.pathSpeedMps = pathSpeed / 3.6
        update.pathLoop = draft.pathLoop
        update.pathRealism = draft.pathRealism
        update.pathSpeedJitterMps = max(0, optional(draft.speedJitterKmh) ?? 0) / 3.6
        if routeDirty { update.route = route }

        if target.latitude != latitude || target.longitude != longitude || target.mode != draft.mode {
            targetCoordinateChangedAt = Date()
        }
        manager.applyTarget(update, rate: draft.rate)
        routeDirty = false
        manager.target.setPathActive(shouldAdvancePath)

        target = manager.target.snapshot()
        if draft.mode == .point && targetSelected { userMovedTarget = true }
        if !quiet { showToast(L10n.text("已应用修改")) }
        return true
    }

    /// Convert once at the verified native map boundary.
    func setPoint(fromMap latitude: Double, longitude: Double) {
        guard allowRouteEditing() else { return }
        let point = mapDatum.wgs(fromMap: latitude, longitude)
        setPoint(latitude: point.latitude, longitude: point.longitude)
        guard mapDatum.confirmedProjection == nil else { return }
        mapTargetSelection = NativeMapSelection(native: GeoPoint(latitude, longitude),
                                                applied: GeoPoint(target.latitude, target.longitude))
    }

    func addRoutePoint(fromMap latitude: Double, longitude: Double) {
        guard allowRouteEditing() else { return }
        let point = mapDatum.wgs(fromMap: latitude, longitude)
        addRoutePoint(latitude: point.latitude, longitude: point.longitude)
        guard mapDatum.confirmedProjection == nil, !route.isEmpty else { return }
        mapRouteSelections[route.count - 1] = NativeMapSelection(
            native: GeoPoint(latitude, longitude), applied: point)
    }

    /// Used by the map, favorites and place search: everything applies immediately.
    func setPoint(latitude: Double, longitude: Double, altitude: Double? = nil, name: String? = nil) {
        guard allowRouteEditing() else { return }
        if draft.mode == .path { routeTargetName = targetName }
        pointTargetName = name
        invalidateRouteRequest()
        mapTargetSelection = nil
        awaitingDeviceCamera = false
        mapCameraCenter = nil
        draft.latitude = String(format: "%.6f", latitude)
        draft.longitude = String(format: "%.6f", longitude)
        if let altitude { draft.altitude = String(format: "%.1f", altitude) }
        draft.mode = .point
        userMovedTarget = true
        targetName = name
        targetSelected = true
        pointTargetSelected = true
        applyDraft(quiet: true)
    }

    /// Clears the target without touching the camera, so the empty state is reachable.
    func clearTarget() {
        if draft.mode == .path { clearRoute(); updateLocationStatus(); return }
        invalidateRouteRequest()
        pointTargetSelected = false
        pointTargetName = nil
        accessory.stopLocation()
        awaitingDeviceLocation = false
        userMovedTarget = true
        targetSelected = false
        targetName = nil
        mapTargetSelection = nil
        updateLocationStatus()
        Log.info(L10n.text("已清除目标位置"))
    }

    /// Only this explicit action copies the observed system fix to the editable target.
    func useDeviceLocation() {
        guard allowRouteEditing() else { return }
        awaitingDeviceCamera = false
        guard let fix = reportedLocation else {
            awaitingDeviceLocation = true
            reporter.requestFix()
            showToast(reporter.detail ?? L10n.text("正在获取系统定位…"))
            return
        }
        setPoint(latitude: fix.latitude, longitude: fix.longitude, name: L10n.text("当前位置"))
        recenterOnTarget()
    }

    func recenterOnTarget() {
        awaitingDeviceCamera = false
        mapCameraCenter = nil
        mapRecenterToken += 1
    }

    private var deviceCameraCenter: CLLocationCoordinate2D? {
        if let fix = mapLocationObservation?.fix, fix.isVisible(at: Date()) { return fix.coordinate }
        return reportedLocation.map { mapDatum.map($0.point) }
    }

    /// Single activation affects the camera only, including when the first fix arrives later.
    func recenterOnDeviceLocation() {
        awaitingDeviceLocation = false
        userMovedTarget = true
        if let center = deviceCameraCenter {
            awaitingDeviceCamera = false
            mapCameraCenter = center
            mapRecenterToken += 1
            showToast(L10n.text("双击使用当前位置"))
        } else if reporter.isAuthorized {
            awaitingDeviceCamera = true
            reporter.requestFix()
            showToast(L10n.text("正在获取系统定位；双击使用当前位置"))
        } else {
            showToast(L10n.text("请先允许定位权限；双击使用当前位置"))
        }
    }

    private func finishDeviceCameraRequest() {
        guard awaitingDeviceCamera, let center = deviceCameraCenter else { return }
        awaitingDeviceCamera = false
        mapCameraCenter = center
        mapRecenterToken += 1
    }

    var accuracyIsAutomatic: Bool { (Double(draft.accuracy) ?? 0) <= 0 }
    var altitudeDisplay: String {
        String(format: "%.1f m", target.resolvedAltitude ?? Double(draft.altitude) ?? 0)
    }
    var accuracyDisplay: String {
        if accuracyIsAutomatic && !target.jitterAccuracy { return L10n.text("自动") }
        return target.resolvedAccuracy.map { String(format: "%.1f m", $0) } ?? "—"
    }

    func adjustQuickValue(_ key: WritableKeyPath<TargetDraft, String>, increase: Bool) {
        if key == \TargetDraft.altitude {
            setQuickParameter(key, value: (Double(draft.altitude) ?? 0) + (increase ? 1 : -1))
            return
        }
        let minimum = 1.0
        let current = Double(draft[keyPath: key])
        let automatic = current == nil || (key == \TargetDraft.accuracy && (current ?? 0) <= 0)
        if !increase && (automatic || (current ?? minimum) <= minimum) {
            draft[keyPath: key] = ""
        } else if automatic {
            draft[keyPath: key] = String(format: "%.1f", minimum)
        } else {
            let stepped = increase ? floor((current ?? minimum) + 1e-8) + 1 : ceil((current ?? minimum) - 1e-8) - 1
            draft[keyPath: key] = String(format: "%.1f", max(minimum, stepped))
        }
        applyDraft(quiet: true)
    }

    func setQuickParameter(_ key: WritableKeyPath<TargetDraft, String>, value: Double) {
        guard value.isFinite else { return }
        draft[keyPath: key] = String(format: "%.1f", value)
        applyDraft(quiet: true)
    }

    func setQuickFlag(_ key: WritableKeyPath<TargetDraft, Bool>, value: Bool) {
        draft[keyPath: key] = value
        applyDraft(quiet: true)
    }

    func setMode(_ mode: TargetMode) {
        guard mode != draft.mode else { return }
        guard !modeSwitchLocked else { showToast(L10n.text("请停止定位再更改模式")); return }
        if draft.mode == .point { pointTargetName = targetName } else { routeTargetName = targetName }
        endRouteSeek()
        if mode != draft.mode { invalidateRouteRequest() }
        draft.mode = mode
        targetName = mode == .point ? pointTargetName : routeTargetName
        targetSelected = mode == .point ? pointTargetSelected : !route.isEmpty
        if !targetSelected && accessory.isLocationDesired { accessory.stopLocation() }
        applyDraft(quiet: true)
    }

    func choosePathSpeedProfile(_ profile: PathSpeedProfile) {
        pathSpeeds[pathSpeedProfile] = Double(draft.pathSpeedKmh) ?? 5
        pathSpeedProfile = profile
        let value = pathSpeeds[profile] ?? (Double(draft.pathSpeedKmh) ?? 5)
        setQuickParameter(\.pathSpeedKmh, value: min(profile.range.upperBound, max(profile.range.lowerBound, value)))
    }

    func applyParameterDraft(_ edited: TargetDraft) {
        guard !modeSwitchLocked || edited.mode == draft.mode else { showToast(L10n.text("请停止定位再更改模式")); return }
        let coordinateEdited = edited.latitude != draft.latitude || edited.longitude != draft.longitude
        draft = edited
        if coordinateEdited && draft.mode == .point { pointTargetSelected = true; targetSelected = true }
        applyDraft()
    }

    // MARK: - Route

    func addRoutePoint(latitude: Double, longitude: Double) {
        guard allowRouteEditing() else { return }
        invalidateRouteRequest()
        recordRouteEdit()
        route.append(RouteVertex(GeoPoint(latitude, longitude)))
        if route.count > LocationTarget.maxRoutePoints {
            route.removeFirst()
            mapRouteSelections = Dictionary(uniqueKeysWithValues: mapRouteSelections.compactMap {
                $0.key > 0 ? ($0.key - 1, $0.value) : nil
            })
        }
        routeDirty = true
        draft.mode = .path
        userMovedTarget = true
        targetSelected = true
        applyDraft(quiet: true)
    }

    func addDrawnRoute(_ coordinates: [CLLocationCoordinate2D]) {
        guard allowRouteEditing() else { return }
        guard draft.mode == .path else { return }
        invalidateRouteRequest()
        let remaining = max(0, LocationTarget.maxRoutePoints - route.count)
        let vertices = coordinates.prefix(remaining).filter(CLLocationCoordinate2DIsValid)
            .map { RouteVertex(mapDatum.wgs(fromMap: $0)) }
        guard vertices.count >= 2 else { showToast(L10n.text("路径点不足或已达上限")); return }
        recordRouteEdit()
        route.append(contentsOf: vertices)
        mapRouteSelections.removeAll()
        routeDirty = true
        userMovedTarget = true
        targetSelected = true
        targetName = L10n.text("手绘路径")
        applyDraft(quiet: true)
    }

    func removeRoutePoint(at index: Int) {
        guard allowRouteEditing() else { return }
        invalidateRouteRequest()
        guard route.indices.contains(index) else { return }
        recordRouteEdit()
        route.remove(at: index)
        mapRouteSelections = Dictionary(uniqueKeysWithValues: mapRouteSelections.compactMap {
            $0.key == index ? nil : ($0.key > index ? $0.key - 1 : $0.key, $0.value)
        })
        routeDirty = true
        if route.isEmpty { targetSelected = false; accessory.stopLocation() }
        applyDraft(quiet: true)
    }

    func clearRoute() {
        guard allowRouteEditing() else { return }
        if !route.isEmpty { recordRouteEdit() }
        endRouteSeek()
        invalidateRouteRequest()
        accessory.stopLocation()
        targetSelected = false
        targetName = nil
        route.removeAll()
        mapRouteSelections.removeAll()
        routeDirty = true
        applyDraft(quiet: true)
    }

    func importGPX(_ url: URL) {
        guard allowRouteEditing() else { return }
        invalidateRouteRequest()
        do {
            let vertices = try GPX.parse(url: url)
            recordRouteEdit()
            route = vertices
            mapTargetSelection = nil
            mapRouteSelections.removeAll()
            routeDirty = true
            draft.mode = .path
            userMovedTarget = true
            targetSelected = !vertices.isEmpty
            targetName = url.deletingPathExtension().lastPathComponent
            applyDraft(quiet: true)
            showToast(L10n.text("已导入 \(vertices.count) 个路径点"))
            Log.ok(L10n.text("导入 GPX：\(url.lastPathComponent)，\(vertices.count) 个点"))
        } catch {
            showToast(error.localizedDescription)
        }
    }

    private struct RouteEditSnapshot {
        var vertices: [RouteVertex]
        var name: String?
        var selections: [Int: NativeMapSelection]
        var speed: String
        var loop: Bool
        var jitter: String
        var profile: PathSpeedProfile
        var realism: Bool
        var progress: Double
    }

    private func recordRouteEdit() {
        let snapshot = manager.target.snapshot()
        routeUndoHistory.append(RouteEditSnapshot(vertices: route, name: targetName, selections: mapRouteSelections,
            speed: draft.pathSpeedKmh, loop: draft.pathLoop, jitter: draft.speedJitterKmh, profile: pathSpeedProfile,
            realism: draft.pathRealism,
            progress: snapshot.routeLengthMeters > 0 ? snapshot.pathTravelledMeters / snapshot.routeLengthMeters : 0))
        if routeUndoHistory.count > 32 { routeUndoHistory.removeFirst() }
        routeUndoCount = routeUndoHistory.count
    }

    func undoRoutePoint() {
        guard allowRouteEditing() else { return }
        if fittingRoute { invalidateRouteRequest(); showToast(L10n.text("已取消贴合路网")); return }
        invalidateRouteRequest()
        guard let previous = routeUndoHistory.popLast() else { showToast(L10n.text("还没有可撤销的路径操作")); return }
        routeUndoCount = routeUndoHistory.count
        endRouteSeek()
        route = previous.vertices
        mapRouteSelections = previous.selections
        targetName = route.isEmpty ? nil : previous.name
        draft.pathSpeedKmh = previous.speed
        draft.pathLoop = previous.loop
        draft.speedJitterKmh = previous.jitter
        draft.pathRealism = previous.realism
        pathSpeedProfile = previous.profile
        targetSelected = !route.isEmpty
        if !targetSelected { accessory.stopLocation() }
        routeDirty = true
        applyDraft(quiet: true)
        manager.target.seekPath(to: previous.progress)
        target = manager.target.snapshot()
        showToast(L10n.text("已撤销上一次路径操作"))
    }

    func beginRouteSeek() {
        pathSeeking = true
        manager.target.setPathActive(false)
    }

    func seekRouteProgress(_ fraction: Double) {
        manager.target.seekPath(to: fraction)
        target = manager.target.snapshot()
    }

    func endRouteSeek() {
        guard pathSeeking else { return }
        pathSeeking = false
        manager.target.setPathActive(shouldAdvancePath)
    }

    func useConstantRouteSpeed() {
        guard allowRouteEditing() else { return }
        recordRouteEdit()
        invalidateRouteRequest()
        route = route.map { RouteVertex($0.point) }
        routeDirty = true
        applyDraft(quiet: true)
    }

    @discardableResult
    func closeRoute() -> Bool {
        guard allowRouteEditing() else { return false }
        guard draft.mode == .path, route.count >= 3, let first = route.first,
              route.last?.point != first.point else { return false }
        addRoutePoint(latitude: first.point.latitude, longitude: first.point.longitude)
        showToast(L10n.text("路径已闭合"))
        return true
    }

    private func invalidateRouteRequest() {
        awaitingRoutePlace = nil
        routeRequest = UUID()
        directions?.cancel()
        directions = nil
        fittingRoute = false
    }

    func fitRouteToRoads() {
        guard allowRouteEditing() else { return }
        guard route.count >= 2 else {
            showToast(L10n.text("请先选择起点和终点")); return
        }
        requestRoadRoute(waypoints: [route[0].point, route[route.count - 1].point])
    }

    private func requestRoadRoute(waypoints: [GeoPoint], destinationName: String? = nil) {
        invalidateRouteRequest()
        let revision = routeRequest
        let datum = mapDatum
        let plan = RoadRoutePlan(points: waypoints, profile: pathSpeedProfile,
                                 speedKmh: Double(draft.pathSpeedKmh) ?? 5)
        guard plan.waypoints.count >= 2 else { showToast(L10n.text("请先选择不同的路径点")); return }
        fittingRoute = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var coordinates: [CLLocationCoordinate2D] = []
                for (start, end) in zip(plan.waypoints, plan.waypoints.dropFirst()) {
                    guard self.routeRequest == revision, !self.routeEditingLocked else { return }
                    let request = MKDirections.Request()
                    request.source = MKMapItem(placemark: MKPlacemark(coordinate: datum.map(start)))
                    request.destination = MKMapItem(placemark: MKPlacemark(coordinate: datum.map(end)))
                    request.transportType = plan.transportType
                    let operation = MKDirections(request: request)
                    self.directions = operation
                    let response = try await operation.calculate()
                    guard let polyline = response.routes.first?.polyline else {
                        throw NSError(domain: "iap2loc.route", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: L10n.text("未找到可用导航路径")])
                    }
                    var leg = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: polyline.pointCount)
                    polyline.getCoordinates(&leg, range: NSRange(location: 0, length: leg.count))
                    if let previous = coordinates.last, let next = leg.first,
                       Geo.distance(GeoPoint(previous.latitude, previous.longitude), GeoPoint(next.latitude, next.longitude)) < 0.5 {
                        coordinates.append(contentsOf: leg.dropFirst())
                    } else { coordinates.append(contentsOf: leg) }
                    guard coordinates.count <= LocationTarget.maxRoutePoints else {
                        throw NSError(domain: "iap2loc.route", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: L10n.text("导航路径点数超出支持范围")])
                    }
                }
                guard self.routeRequest == revision else { return }
                self.fittingRoute = false
                self.directions = nil
                guard datum == self.mapDatum else { self.showToast(L10n.text("地图坐标已更新，请重新贴合路网")); return }
                guard coordinates.count >= 2, coordinates.count <= LocationTarget.maxRoutePoints else {
                    self.showToast(L10n.text("导航路径点数超出支持范围")); return
                }
                self.applyRoadRoute(coordinates.map { RouteVertex(datum.wgs(fromMap: $0)) }, destinationName: destinationName)
                if destinationName != nil { self.recenterOnTarget() }
                self.showToast(L10n.text("已贴合路网"))
            } catch {
                guard self.routeRequest == revision else { return }
                self.fittingRoute = false
                self.directions = nil
                self.showToast(error.localizedDescription)
            }
        }
    }

    func applyRoadRoute(_ vertices: [RouteVertex], destinationName: String? = nil) {
        guard allowRouteEditing(), draft.mode == .path || destinationName != nil,
              vertices.count >= 2, vertices.count <= LocationTarget.maxRoutePoints else { return }
        recordRouteEdit()
        if draft.mode == .point { pointTargetName = targetName }
        draft.mode = .path
        if let destinationName { targetName = destinationName; routeTargetName = destinationName }
        userMovedTarget = true
        route = vertices
        mapRouteSelections.removeAll()
        routeDirty = true
        targetSelected = true
        applyDraft(quiet: true)
    }

    // MARK: - Favorites

    var currentFavorite: Favorite? {
        guard targetSelected else { return nil }
        if draft.mode == .path { return favorites.first { $0.route == route } }
        let point = GeoPoint(target.latitude, target.longitude)
        return favorites.first { $0.route == nil && Geo.distance($0.coordinate, point) < 1 }
    }
    private var favoriteRemovalWindow: TimeInterval { 4 }

    func requestFavoriteRemoval() {
        guard let favorite = currentFavorite else { return }
        if let pending = pendingFavoriteRemoval, pending.id == favorite.id,
           Date().timeIntervalSince(pending.date) <= favoriteRemovalWindow {
            removeFavorite(favorite.id)
            pendingFavoriteRemoval = nil
            showToast(L10n.text("已取消收藏"))
        } else {
            pendingFavoriteRemoval = (favorite.id, Date())
            showToast(L10n.text("再点一次取消收藏"))
        }
    }

    func configurationDidChange() {
        favorites = config.favoritesSnapshot
        accessory.restartAfterIdentityChange()
        objectWillChange.send()
        showToast(L10n.text("已导入配置，共 \(favorites.count) 个收藏位置"))
    }

    func importConfiguration(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try config.importData(Data(contentsOf: url))
        configurationDidChange()
    }


    func addFavorite(name: String) {
        guard let latitude = Double(draft.latitude), let longitude = Double(draft.longitude) else {
            showToast(L10n.text("经纬度格式不正确"))
            return
        }
        let savedRoute = draft.mode == .path ? route : nil
        guard savedRoute?.isEmpty != true else { showToast(L10n.text("请先绘制路径")); return }
        config.addFavorite(name: name, latitude: savedRoute?.first?.point.latitude ?? latitude,
                           longitude: savedRoute?.first?.point.longitude ?? longitude,
                           altitude: optional(draft.altitude), accuracy: optional(draft.accuracy), route: savedRoute,
                           pathSpeedMps: draft.mode == .path ? target.pathSpeedMps : nil,
                           pathLoop: draft.mode == .path ? draft.pathLoop : nil,
                           pathSpeedJitterMps: draft.mode == .path ? target.pathSpeedJitterMps : nil,
                           pathSpeedProfile: draft.mode == .path ? pathSpeedProfile.rawValue : nil,
                           pathRealism: draft.mode == .path ? draft.pathRealism : nil)
        favorites = config.favoritesSnapshot
        showToast(L10n.text("已收藏"))
    }

    func removeFavorite(_ id: String) {
        config.removeFavorite(id: id)
        favorites = config.favoritesSnapshot
    }

    func useFavorite(_ favorite: Favorite) {
        guard allowRouteEditing() else { return }
        if let vertices = favorite.route, !vertices.isEmpty {
            if draft.mode == .point { pointTargetName = targetName }
            recordRouteEdit()
            invalidateRouteRequest()
            mapTargetSelection = nil
            mapRouteSelections.removeAll()
            route = vertices
            routeDirty = true
            draft.mode = .path
            draft.pathSpeedKmh = String(format: "%.1f", (favorite.pathSpeedMps ?? 5 / 3.6) * 3.6)
            draft.pathLoop = favorite.pathLoop ?? true
            draft.pathRealism = favorite.pathRealism ?? false
            draft.speedJitterKmh = String(format: "%.1f", (favorite.pathSpeedJitterMps ?? 0) * 3.6)
            pathSpeedProfile = PathSpeedProfile(rawValue: favorite.pathSpeedProfile ?? "") ?? .custom
            if let altitude = favorite.altitude { draft.altitude = String(format: "%.1f", altitude) }
            if let accuracy = favorite.accuracy { draft.accuracy = String(format: "%.1f", accuracy) }
            targetName = favorite.name
            targetSelected = true
            userMovedTarget = true
            applyDraft(quiet: true)
            recenterOnTarget()
            return
        }
        setPoint(latitude: favorite.latitude, longitude: favorite.longitude,
                 altitude: favorite.altitude, name: favorite.name)
        if let accuracy = favorite.accuracy { draft.accuracy = String(format: "%.1f", accuracy) }
        applyDraft(quiet: true)
        recenterOnTarget()
    }

    // MARK: - Search

    func searchPlaces() {
        guard !searching else { return }
        searching = true
        searchError = nil
        let searchDatum = mapDatum
        PlaceSearchService.search(placeQuery, near: GeoPoint(target.latitude, target.longitude), datum: searchDatum) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.searching = false
                guard searchDatum == self.mapDatum else { self.searchPlaces(); return }
                switch result {
                case let .success(places):
                    self.places = places
                    if places.isEmpty { self.searchError = L10n.text("没有找到匹配的地点") }
                case let .failure(error):
                    self.searchError = error.localizedDescription
                    self.places = []
                }
            }
        }
    }

    func usePlace(_ place: Place) {
        guard allowRouteEditing() else { return }
        let point = place.mapPoint.map { mapDatum.wgs(fromMap: $0) } ?? GeoPoint(place.latitude, place.longitude)
        setPoint(latitude: point.latitude, longitude: point.longitude, name: place.name)
        mapTargetSelection = mapDatum.confirmedProjection == nil ? place.mapPoint.map { NativeMapSelection(
            native: $0, applied: GeoPoint(target.latitude, target.longitude)) } : nil
        placeQuery = place.name
        places = []
        recenterOnTarget()
    }

    /// Uses the observed system fix as the origin; never falls back to the selected target.
    func routeFromCurrentLocation(to place: Place) {
        guard allowRouteEditing() else { return }
        guard let fix = reportedLocation else {
            invalidateRouteRequest()
            awaitingRoutePlace = place
            reporter.requestFix()
            showToast(reporter.detail ?? L10n.text("正在获取当前位置以规划路径…"))
            return
        }
        let destination = place.mapPoint.map { mapDatum.wgs(fromMap: $0) } ?? GeoPoint(place.latitude, place.longitude)
        requestRoadRoute(waypoints: [fix.point, destination], destinationName: place.name)
        showToast(L10n.text("正在从当前位置规划路径…"))
    }

    // MARK: - Identity

    func refreshIdentity() {
        identity.refresh()
        loadEndpointDiagnostics()
    }

    /// Diagnostics resolves sharedClient too; reading it on the main actor would undo the
    /// background warm-up above and make the first map frame wait for the private XPC client.
    private func loadEndpointDiagnostics() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let text = VirtualAccessory.diagnostics
            Task { @MainActor [weak self] in self?.endpointDiagnostics = text }
        }
    }

    /// Called after a successful import. A session that started without material cannot
    /// authenticate, so it is rebuilt here instead of waiting for a manual restart.
    func applyImportedIdentity() {
        authenticationRejected = false
        IdentitySource.prime()
        refreshIdentity()
        accessory.restartAfterIdentityChange()
        refreshLater()
    }

    // MARK: - Helpers

    private func optional(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return Double(trimmed)
    }

    func showToast(_ message: String) {
        toastWork?.cancel()
        self.toast = message
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }
}

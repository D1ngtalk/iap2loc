import Foundation
import Combine
import CoreLocation
import UIKit
import UserNotifications
import ActivityKit

enum LocationSettingsShortcut {
    static let installURL = URL(string: "https://www.icloud.com/shortcuts/53090711dfc74f57a1d9d41d1c81cf18")!
    static var runURL: URL {
        var url = URLComponents()
        url.scheme = "shortcuts"; url.host = "run-shortcut"
        url.queryItems = [URLQueryItem(name: "name", value: "打开定位服务")]
        return url.url!
    }
    @MainActor static func install() { UIApplication.shared.open(installURL) }
}

@MainActor
final class LocationRefreshController: ObservableObject {
    @Published private(set) var state: LocationRefreshState
    @Published private(set) var diagnostic: String?
    @Published private(set) var backgroundPaused = false
    private weak var model: AppModel?
    private let defaults: UserDefaults
    private static let storageKey = "locationRefreshWorkflow"
    private let probeQueue = DispatchQueue(label: "iap2.location-refresh-probe", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var foreground = true
    private var video: RefreshVideo?
    private var finishedAt: Date?

    var suppressPrompt: Bool {
        state.phase.isActive || finishedAt.map { Date().timeIntervalSince($0) < 10 } == true
    }

    init(model: AppModel, defaults: UserDefaults = .standard) {
        self.model = model; self.defaults = defaults
        state = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(LocationRefreshState.self, from: $0) }
            ?? LocationRefreshState()
        // Retire reminders scheduled by builds that used local notifications.
        let ids = ["iap2loc.location-refresh.reminder"]
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    private var starting = false
    func start(promptURL: URL? = nil) async {
        guard !starting, !state.phase.isActive else { return }
        starting = true
        defer { starting = false }
        guard model?.hasRunningSession == true else {
            diagnostic = L10n.text("请先启动定位，再刷新系统定位。")
            return
        }
        if let promptURL, model?.currentRefreshURL != promptURL { return }
        diagnostic = nil
        model?.endRefreshPreview()
        video?.stop()
        video = nil
        var next = LocationRefreshState(); next.start()
        update(next)
        startPolling()
        await openSettings()
    }

    func cancel() {
        var next = state; next.cancel()
        update(next)
    }

    @Published private(set) var preparingVideo = false
    @Published private(set) var videoFailed = false
    func openSettings() async {
        guard !preparingVideo, state.phase.isActive else { return }
        preparingVideo = true
        videoFailed = false
        defer { preparingVideo = false }
        startPolling()
        if video?.active != true {
            video?.stop()
            let result = await Self.launchVideo { attempt in
                guard self.canLaunch else { return .cancelled }
                let player = RefreshVideo()
                self.video = player
                Log.info("PiP preparing attempt=\(attempt)")
                let ready = await player.start(self.state)
                guard self.video === player, self.canLaunch else {
                    player.stop()
                    Log.info("PiP launch cancelled")
                    return .cancelled
                }
                if ready && player.active { return .started }
                player.stop()
                self.video = nil
                return player.timedOut ? .timeout : .failed
            }
            guard result != .cancelled, canLaunch else { return }
            if result != .started || video?.active != true {
                videoFailed = true
                let message = L10n.text("画中画启动失败，请重试或手动打开定位服务设置。")
                diagnostic = message
                model?.showToast(message)
                return
            }
            diagnostic = nil
        }
        runShortcut()
    }

    private var canLaunch: Bool {
        foreground && state.phase.isActive && model?.hasRunningSession == true && !Task.isCancelled
    }

    enum LaunchResult { case started, timeout, failed, cancelled }

    static func launchVideo(_ attempt: (Int) async -> LaunchResult) async -> LaunchResult {
        let first = await attempt(1)
        guard first == .timeout else { return first }
        // Allow the previous AVKit session to detach before replacing its source.
        await Task.yield()
        guard !Task.isCancelled else { return .cancelled }
        return await attempt(2)
    }

    func runShortcut() {
        guard foreground, state.phase.isActive else { return }
        acquireBackgroundTime()
        Log.info("PiP opening shortcut active=\(video?.active == true)")
        UIApplication.shared.open(LocationSettingsShortcut.runURL) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor in self?.diagnostic = L10n.text("无法运行快捷指令，请先添加“打开定位服务”快捷指令。") }
        }
    }

    func setForeground(_ active: Bool) {
        foreground = active
        guard state.phase.isActive else { return }
        Log.info("PiP foreground=\(active) active=\(video?.active == true)")
        if active {
            backgroundPaused = false
            endBackgroundTime()
            startPolling()
        } else if backgroundTask == .invalid {
            acquireBackgroundTime()
        }
    }

    private func startPolling() {
        guard timer == nil, state.phase.isActive else { return }
        let timer = DispatchSource.makeTimerSource(queue: probeQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(500), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            // Core Location availability can perform IPC: sample on the utility queue.
            let enabled = CLLocationManager.locationServicesEnabled()
            Task { @MainActor [weak self] in self?.receiveServices(enabled) }
        }
        self.timer = timer; timer.resume()
    }

    private func receiveServices(_ enabled: Bool) {
        guard state.phase.isActive else { return }
        guard model?.accessory.isLocationDesired == true else { cancel(); return }
        if state.phase == .enableAirplane {
            probeQueue.async { [weak self] in
                var error: NSString?
                let airplane = IAP2ReadAirplaneMode(&error)?.boolValue
                Task { @MainActor [weak self] in
                    guard let self, self.state.phase == .enableAirplane else { return }
                    if airplane == nil {
                        self.diagnostic = L10n.text("此系统无法读取飞行模式状态，请开启飞行模式后返回应用重试。")
                        var next = self.state
                        next.phase = .unavailable; next.deadline = nil
                        self.update(next)
                        return
                    }
                    self.advance(servicesEnabled: enabled, airplaneEnabled: airplane)
                }
            }
        } else { advance(servicesEnabled: enabled, airplaneEnabled: nil) }
    }

    private func advance(servicesEnabled: Bool, airplaneEnabled: Bool?) {
        let now = Date()
        let freshAdoption = model.map { model in
            guard model.locationStatus == .effective, let fix = model.reporter.fix,
                  let began = state.verificationBeganAt else { return false }
            return fix.producedByAccessory == true && fix.isFresh(at: now) && fix.timestamp >= began
        } ?? false
        var next = state
        next.observe(servicesEnabled: servicesEnabled, airplaneEnabled: airplaneEnabled, adopted: freshAdoption, now: now)
        if next != state { update(next) }
        else { video?.render(next) }
    }

    private func update(_ next: LocationRefreshState) {
        state = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.storageKey) }
        if !next.phase.isActive {
            finishedAt = Date()
            if next.phase == .cancelled { video?.stop() }
            else { video?.finish(next) }

            timer?.cancel(); timer = nil
            endBackgroundTime()
            backgroundPaused = false
        }
        if next.phase.isActive { video?.render(next) }
    }

    private func acquireBackgroundTime() {
        guard backgroundTask == .invalid, state.phase.isActive else { return }
        backgroundPaused = false
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "iap2loc.location-refresh") { [weak self] in
            guard let self else { return }
            self.endBackgroundTime()
            if self.video?.active != true {
                self.backgroundPaused = true
                self.timer?.cancel(); self.timer = nil
            }
        }
        if backgroundTask == .invalid && !foreground && video?.active != true {
            backgroundPaused = true
            timer?.cancel(); timer = nil
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask; backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    deinit { timer?.cancel() }
}

@MainActor
protocol RefreshPreview {
    var hasEnded: Bool { get }
    func end()
}

/// Separate from the session activity so leaving the app cannot end normal status updates.
@available(iOS 18.0, *)
@MainActor
final class TransientRefreshPrompt: RefreshPreview {
    private let activity: Activity<LocationActivityAttributes>
    private let snapshot: LocationStatusSnapshot

    var hasEnded: Bool {
        activity.activityState == .ended || activity.activityState == .dismissed
    }

    init?(snapshot: LocationStatusSnapshot) {
        self.snapshot = snapshot
        do {
            let created = try Activity<LocationActivityAttributes>.request(
                attributes: LocationActivityAttributes(),
                content: snapshot.activityContent,
                pushType: nil, style: .transient)
            activity = created
            let start = Date()
            Log.info("Refresh: transient requested score=\(snapshot.activityContent.relevanceScore) state=\(created.activityState)")
            Task {
                for await state in created.activityStateUpdates {
                    if state == .ended || state == .dismissed {
                        Log.info("Refresh: transient \(state) after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
                        break
                    }
                }
            }
        } catch {
            Log.warn("Refresh: transient request failed: \(error.localizedDescription)")
            return nil
        }
    }

    func end() {
        guard !hasEnded else { return }
        Task { [activity, snapshot] in
            await activity.end(snapshot.activityContent, dismissalPolicy: .immediate)
        }
    }
}

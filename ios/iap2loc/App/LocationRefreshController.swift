import Foundation
import Combine
import CoreLocation
import UIKit
import UserNotifications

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
    private var finishedAt: Date?
    private let notifications = RefreshNotifications()
    private var disableAlerts = DisableServicesAlerts()

    var presentation: LocationRefreshPresentation? {
        guard state.phase.isActive || finishedAt.map({ Date().timeIntervalSince($0) < 10 }) == true else { return nil }
        var result = state.presentation
        if disableAlerts.isReminder { result?.isReminder = true }
        return result
    }

    init(model: AppModel, defaults: UserDefaults = .standard) {
        self.model = model; self.defaults = defaults
        state = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(LocationRefreshState.self, from: $0) }
            ?? LocationRefreshState()
        notifications.onOpenSettings = { [weak self] in self?.openSettings() }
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
        let permitted = await notifications.requestPermission()
        guard model?.hasRunningSession == true else { return }
        if let promptURL, model?.currentRefreshURL != promptURL { return }
        diagnostic = permitted ? nil : L10n.text("通知未获允许；后台时间不足时，请返回应用继续查看刷新步骤。")
        var next = LocationRefreshState(); next.start()
        update(next, alert: false)
        acquireBackgroundTime()
        startPolling()
        openSettings()
    }

    func cancel() {
        var next = state; next.cancel()
        update(next, alert: false)
    }

    func openSettings() {
        if state.phase.isActive { acquireBackgroundTime(); startPolling() }
        UIApplication.shared.open(LocationSettingsShortcut.runURL) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor in self?.diagnostic = L10n.text("无法运行快捷指令，请先添加“打开定位服务”快捷指令。") }
        }
    }

    func setForeground(_ active: Bool) {
        foreground = active
        guard state.phase.isActive else { return }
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
                        self.update(next, alert: true)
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
        if next != state {
            update(next, alert: next.phase != .verifying)
        } else if next.phase == .disableServices, servicesEnabled, !backgroundPaused,
                  model?.hasRunningSession == true, disableAlerts.takeIfDue(at: now) {
            model?.refreshActivityForLocationRefresh(alert: true)
        }
    }

    private func update(_ next: LocationRefreshState, alert: Bool) {
        disableAlerts.reset(for: next.phase, immediate: alert)
        state = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.storageKey) }
        if !next.phase.isActive {
            finishedAt = Date()
            timer?.cancel(); timer = nil
            endBackgroundTime()
            backgroundPaused = false
        }
        model?.refreshActivityForLocationRefresh(alert: alert)
        notifications.update(next, hasActivity: model?.hasRefreshActivity == true)
    }

    private func acquireBackgroundTime() {
        guard backgroundTask == .invalid, state.phase.isActive else { return }
        backgroundPaused = false
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "iap2loc.location-refresh") { [weak self] in
            guard let self else { return }
            self.backgroundPaused = true
            self.timer?.cancel(); self.timer = nil
            self.notifications.backgroundExpired(self.state)
            self.endBackgroundTime()
        }
        if backgroundTask == .invalid && !foreground {
            backgroundPaused = true
            timer?.cancel(); timer = nil
            notifications.backgroundExpired(state)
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
private final class RefreshNotifications: NSObject, UNUserNotificationCenterDelegate {
    var onOpenSettings: (() -> Void)?
    private let center = UNUserNotificationCenter.current()
    private let identifier = "iap2loc.location-refresh.reminder"

    override init() {
        super.init()
        center.delegate = self
    }

    func requestPermission() async -> Bool {
        let action = UNNotificationAction(identifier: "open-location-settings", title: L10n.text("打开定位服务设置"), options: .foreground)
        let category = UNNotificationCategory(identifier: "location-refresh", actions: [action], intentIdentifiers: [])
        var categories = await center.notificationCategories()
        categories.insert(category); center.setNotificationCategories(categories)
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func update(_ state: LocationRefreshState, hasActivity: Bool) {
        // The system owns the already scheduled 20-second reminder. Do not cancel it
        // merely because an in-process poll also reached the deadline.
        if state.phase == .enableServices { return }
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        if state.phase == .countdown, let deadline = state.deadline {
            schedule(title: LocationRefreshPhase.enableServices.title(), body: LocationRefreshPhase.enableServices.detail(),
                     after: max(1, deadline.timeIntervalSinceNow))
        } else if state.phase == .disableServices {
            // Leave room for both ActivityKit alerts before a banner can displace them.
            schedule(title: state.phase.title(), body: state.phase.detail(), after: hasActivity ? 12 : 3)
        } else if state.phase == .enableAirplane {
            schedule(title: state.phase.title(), body: state.phase.detail(), after: 1)
        } else if state.phase == .unavailable {
            schedule(title: state.phase.title(), body: state.phase.detail(), after: 1)
        } else if state.phase == .succeeded || state.phase == .cancelled || state.phase == .failed {
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
        }
    }

    func backgroundExpired(_ state: LocationRefreshState) {
        guard state.phase.isActive, state.phase != .countdown else { return }
        schedule(title: state.phase.title(), body: L10n.text("后台检测已暂停，请返回 iap2loc 继续确认定位状态。"), after: 1)
    }

    private func schedule(title: String, body: String, after delay: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        content.categoryIdentifier = "location-refresh"
        let request = UNNotificationRequest(identifier: identifier, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false))
        center.add(request) { error in
            if let error { Log.warn("Location refresh notification: \(error.localizedDescription)") }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor [weak self] in
            if response.actionIdentifier == "open-location-settings" { self?.onOpenSettings?() }
            completionHandler()
        }
    }
}

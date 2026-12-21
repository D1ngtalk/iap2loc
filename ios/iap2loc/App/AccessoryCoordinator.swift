import Foundation
import Combine

enum LocationRunState: Equatable {
    case idle, preparing, running, stopping
    case failed(String)

    var title: String {
        switch self {
        case .idle: return L10n.text("未启动")
        case .preparing: return L10n.text("启动中")
        case .running: return L10n.text("定位中")
        case .stopping: return L10n.text("停止中")
        case .failed: return L10n.text("连接异常")
        }
    }

    var isDesired: Bool {
        switch self {
        case .idle, .failed: return false
        case .preparing, .running, .stopping: return true
        }
    }
}

enum AccessoryLinkState: Equatable {
    case unavailable(String), idle, connecting(SessionStage), ready, failed(String)

    var title: String {
        switch self {
        case .unavailable: return L10n.text("端点不可用")
        case .idle: return L10n.text("未连接")
        case let .connecting(stage): return stage == .connecting ? L10n.text("连接中") : stage.text
        case .ready: return L10n.text("已连接")
        case .failed: return L10n.text("连接失败")
        }
    }

    var isReady: Bool { self == .ready }
}

enum AccessoryStateResolver {
    static func resolve(desired: Bool, unavailable: String?, snapshots: [SessionSnapshot]) -> AccessoryLinkState {
        if let unavailable, !unavailable.isEmpty { return .unavailable(unavailable) }
        guard let first = snapshots.first else { return .idle }
        if first.authenticationFailed { return .failed(L10n.text("MFi 认证被拒绝，请检查身份材料")) }
        if first.identification == .rejected { return .failed(L10n.text("配件身份被拒绝，请检查配件配置")) }
        if first.stage == .authenticating && !first.hasIdentity {
            return .failed(L10n.text("未配置 MFi 身份，请在设置中导入私钥与证书"))
        }
        switch first.stage {
        case .failed: return .failed(first.error ?? L10n.text("链路中断"))
        case .streaming, .waitingSubscription: return .ready
        case .stopped: return .idle
        case .connecting, .link, .identifying, .authenticating: return .connecting(first.stage)
        }
    }
}

/// The production driver uses the existing protocol teardown and endpoint factory unchanged.
/// Serialising replacement/close keeps those blocking operations off the main actor.
protocol AccessorySessionManaging: AnyObject {
    func open(rate: Int, completion: @escaping () -> Void)
    func close(completion: @escaping () -> Void)
    var snapshots: [SessionSnapshot] { get }
}

final class AccessorySessionDriver: AccessorySessionManaging {
    private let manager: SessionManager
    private let settings: AppSettings
    private let profile: () -> AccessoryProfile
    private let queue = DispatchQueue(label: "iap2.accessory-lifecycle", qos: .userInitiated)

    init(manager: SessionManager, settings: AppSettings, profile: @escaping () -> AccessoryProfile) {
        self.manager = manager
        self.settings = settings
        self.profile = profile
    }

    var snapshots: [SessionSnapshot] { manager.list().map(SessionSnapshot.init) }

    func open(rate: Int, completion: @escaping () -> Void) {
        // Read UI-owned preferences before handing work to the serial queue.
        let options = settings.virtualAccessoryOptions
        let request = RunRequest(label: L10n.text("虚拟配件"), rate: rate, identityDirectory: nil,
                                 transportComponent: .usb, profile: profile(),
                                 makeTransport: { try VirtualAccessory.makeTransport(options: options) })
        queue.async { [manager] in
            manager.stopAll()
            manager.add(request)
            DispatchQueue.main.async(execute: completion)
        }
    }

    func close(completion: @escaping () -> Void) {
        queue.async { [manager] in
            manager.stopAll()
            DispatchQueue.main.async(execute: completion)
        }
    }

    deinit {
        let manager = manager
        queue.async { manager.stopAll() }
    }
}

/// Location intent, actual streaming and accessory connectivity are independent. The UI sends
/// intents here; it never registers endpoints or manages retry timers itself.
@MainActor
final class AccessoryCoordinator: ObservableObject {
    static let maxRetries = 3
    typealias Schedule = (TimeInterval, @escaping () -> Void) -> (() -> Void)

    @Published private(set) var location: LocationRunState = .idle
    @Published private(set) var link: AccessoryLinkState = .idle
    @Published private(set) var diagnostic: String?
    @Published private(set) var retryCount = 0

    private let driver: AccessorySessionManaging
    private let unavailableReason: () -> String?
    private let startReporting: () -> Void
    private let stopReporting: () -> Void
    private let schedule: Schedule
    private var wantsLocation = false
    private var terminalFailure = false
    private var operationPending = false
    private var cancelScheduledRetry: (() -> Void)?
    private var stopWaiters: [() -> Void] = []
    private var generation = UUID()
    private var rate = 250

    convenience init(manager: SessionManager, settings: AppSettings, reporter: LocationReporter,
                     profile: @escaping () -> AccessoryProfile) {
        self.init(driver: AccessorySessionDriver(manager: manager, settings: settings, profile: profile),
                  unavailableReason: {
                      VirtualAccessory.isAvailable ? nil : (VirtualAccessory.loadError ?? L10n.text("当前系统不支持虚拟配件端点"))
                  }, startReporting: { if settings.keepAlive { reporter.start() } },
                  stopReporting: { reporter.stop() })
    }

    init(driver: AccessorySessionManaging, unavailableReason: @escaping () -> String?,
         startReporting: @escaping () -> Void, stopReporting: @escaping () -> Void,
         schedule: @escaping Schedule = AccessoryCoordinator.scheduleOnMain) {
        self.driver = driver
        self.unavailableReason = unavailableReason
        self.startReporting = startReporting
        self.stopReporting = stopReporting
        self.schedule = schedule
    }

    deinit { cancelScheduledRetry?() }

    var isLocationDesired: Bool { wantsLocation }

    func startLocation(rate: Int) {
        guard !wantsLocation, location != .stopping else { return }
        self.rate = rate
        generation = UUID()
        terminalFailure = false
        retryCount = 0
        diagnostic = nil
        wantsLocation = true
        guard let reason = unavailableReason() else {
            startReporting()
            openSession()
            return
        }
        fail(reason, unavailable: true)
    }

    func stopLocation(completion: (() -> Void)? = nil) {
        if let completion { stopWaiters.append(completion) }
        guard location != .stopping else { return }
        wantsLocation = false
        terminalFailure = false
        generation = UUID()
        cancelRetry()
        diagnostic = nil
        stopReporting()
        location = .stopping
        operationPending = true
        let token = generation
        driver.close { [weak self] in
            guard let self else { return }
            if self.generation == token {
                self.operationPending = false
                self.location = .idle
                self.link = .idle
                Log.info(L10n.text("[配件管理] 定位已停止，虚拟配件已释放"))
            }
            self.flushStopWaiters()
        }
    }

    private func flushStopWaiters() {
        guard !stopWaiters.isEmpty else { return }
        let waiters = stopWaiters
        stopWaiters.removeAll()
        for waiter in waiters { waiter() }
    }

    /// Explicit recovery after a failed start, using the current rate rather than a stale one.
    func retryNow(rate: Int) {
        guard case .failed = location else { return }
        startLocation(rate: rate)
    }

    func restartAfterIdentityChange() {
        guard wantsLocation, location != .stopping else { return }
        generation = UUID()
        cancelRetry()
        retryCount = 0
        openSession()
    }

    func resumeIfNeeded() {
        guard wantsLocation, !terminalFailure, !operationPending, cancelScheduledRetry == nil else { return }
        // Going foreground follows the same bounded retry policy as polling.
        refresh(snapshots: driver.snapshots)
    }

    private func openSession() {
        guard wantsLocation, !terminalFailure else { return }
        location = .preparing
        link = .connecting(.connecting)
        operationPending = true
        let token = generation
        driver.open(rate: rate) { [weak self] in
            guard let self, self.generation == token else { return }
            self.operationPending = false
        }
        Log.info(L10n.text("[配件管理] 创建虚拟配件连接（尝试 \(retryCount + 1)）"))
    }

    func refresh(snapshots: [SessionSnapshot]) {
        guard wantsLocation, !terminalFailure, !operationPending else { return }
        let resolved = AccessoryStateResolver.resolve(desired: true, unavailable: unavailableReason(), snapshots: snapshots)
        if resolved != link { link = resolved }
        switch resolved {
        case .ready:
            if cancelScheduledRetry != nil { generation = UUID() }
            cancelRetry()
            if snapshots.first?.subscribed == true {
                if retryCount != 0 { retryCount = 0 }
                if diagnostic != nil { diagnostic = nil }
                if location != .running { location = .running }
            } else {
                if location != .preparing { location = .preparing }
                let message = L10n.text("配件已连接，等待系统订阅定位数据")
                if diagnostic != message { diagnostic = message }
            }
        case let .failed(message):
            if snapshots.first?.authenticationFailed == true || snapshots.first?.identification == .rejected ||
                (snapshots.first?.stage == .authenticating && snapshots.first?.hasIdentity == false) {
                fail(message)
            } else {
                scheduleRetry(after: message)
            }
        case let .unavailable(message): fail(message, unavailable: true)
        case .connecting:
            if location != .preparing { location = .preparing }
        case .idle:
            scheduleRetry(after: L10n.text("虚拟配件连接已结束"))
        }
    }

    private func fail(_ message: String, unavailable: Bool = false) {
        terminalFailure = true
        wantsLocation = false
        generation = UUID()
        cancelRetry()
        operationPending = false
        location = .failed(message)
        link = unavailable ? .unavailable(message) : .failed(message)
        diagnostic = message
        stopReporting()
        driver.close(completion: {})
        Log.error(L10n.text("[配件管理] \(message)"))
    }

    private func scheduleRetry(after message: String) {
        guard cancelScheduledRetry == nil else { return }
        guard retryCount < Self.maxRetries else {
            fail(L10n.text("重试 \(Self.maxRetries) 次后仍失败：\(message)"))
            return
        }
        retryCount += 1
        location = .preparing
        diagnostic = L10n.text("连接失败，正在重试（\(retryCount)/\(Self.maxRetries)）")
        Log.warn(L10n.text("[配件管理] \(diagnostic ?? "")：\(message)"))
        let token = generation
        cancelScheduledRetry = schedule(Double(retryCount) * 1.5) { [weak self] in
            guard let self, self.generation == token, self.wantsLocation, !self.terminalFailure else { return }
            self.cancelScheduledRetry = nil
            self.openSession()
        }
    }

    private func cancelRetry() {
        cancelScheduledRetry?()
        cancelScheduledRetry = nil
    }

    nonisolated private static func scheduleOnMain(after delay: TimeInterval, action: @escaping () -> Void) -> (() -> Void) {
        let work = DispatchWorkItem(block: action)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        return { work.cancel() }
    }
}

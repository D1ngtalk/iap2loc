import Foundation

enum LocationRefreshPhase: String, Codable {
    case idle, disableServices, countdown, enableServices, verifying, enableAirplane, succeeded, failed, cancelled, unavailable

    var isActive: Bool {
        switch self {
        case .disableServices, .countdown, .enableServices, .verifying, .enableAirplane: return true
        default: return false
        }
    }

    func title(languageCode: String? = nil) -> String {
        switch self {
        case .idle: return L10n.text("刷新定位", languageCode: languageCode)
        case .disableServices: return L10n.text("请关闭定位服务", languageCode: languageCode)
        case .countdown: return L10n.text("保持定位服务关闭", languageCode: languageCode)
        case .enableServices: return L10n.text("请重新开启定位服务", languageCode: languageCode)
        case .verifying: return L10n.text("正在确认定位结果", languageCode: languageCode)
        case .enableAirplane: return L10n.text("请开启飞行模式后重试", languageCode: languageCode)
        case .succeeded: return L10n.text("定位刷新已生效", languageCode: languageCode)
        case .failed: return L10n.text("定位刷新未生效", languageCode: languageCode)
        case .cancelled: return L10n.text("已取消刷新定位", languageCode: languageCode)
        case .unavailable: return L10n.text("无法检测飞行模式", languageCode: languageCode)
        }
    }

    func detail(languageCode: String? = nil) -> String {
        switch self {
        case .disableServices: return L10n.text("在系统设置中关闭定位服务，关闭后开始倒计时。", languageCode: languageCode)
        case .countdown: return L10n.text("等待 20 秒后再开启定位服务。", languageCode: languageCode)
        case .enableServices: return L10n.text("20 秒已到，请在系统设置中重新开启定位服务。", languageCode: languageCode)
        case .verifying: return L10n.text("等待新的系统定位，最多检查 5 秒。", languageCode: languageCode)
        case .enableAirplane: return L10n.text("本次尚未生效。请手动开启飞行模式，检测到后将再次提示关闭定位服务。", languageCode: languageCode)
        case .succeeded: return L10n.text("系统已回报重新开启后产生的有效配件定位。", languageCode: languageCode)
        case .failed: return L10n.text("再次尝试仍未生效，请检查配件身份和连接日志。", languageCode: languageCode)
        case .unavailable: return L10n.text("请手动开启飞行模式后，返回应用再次点击“刷新定位”。", languageCode: languageCode)
        default: return ""
        }
    }
}

struct LocationRefreshPresentation: Codable, Hashable {
    var phase: LocationRefreshPhase
    var deadline: Date?
    var isReminder: Bool? = nil

    func instruction(languageCode: String?) -> String {
        if phase == .disableServices && isReminder == true {
            return L10n.text("关闭定位服务后，20 秒倒计时会自动开始。", languageCode: languageCode)
        }
        return phase.detail(languageCode: languageCode)
    }
}

/// Driven by fresh service observations, never by a detached delayed callback.
struct DisableServicesAlerts {
    private var due: Date?
    private(set) var isReminder = false
    private var firstSent = false

    mutating func reset(for phase: LocationRefreshPhase, immediate: Bool, now: Date = Date()) {
        isReminder = false
        firstSent = immediate
        due = phase == .disableServices ? now.addingTimeInterval(immediate ? 4 : 2.5) : nil
    }

    mutating func takeIfDue(at now: Date, previewEnded: Bool? = nil) -> Bool {
        guard let due, now >= due else { return false }
        self.due = nil
        // Do not replay missed alerts after a long suspension.
        guard now.timeIntervalSince(due) < 3 else { return false }
        // A successful transient request replaces the repeat sequence.
        if let previewEnded { return previewEnded }
        isReminder = firstSent
        if !firstSent { self.due = now.addingTimeInterval(4) }
        firstSent = true
        return true
    }
}

/// Pure transitions: only observed system changes advance the workflow, never assumed toggles.
struct LocationRefreshState: Codable, Equatable {
    var phase: LocationRefreshPhase = .idle
    var deadline: Date?
    var verificationBeganAt: Date?
    var attempt = 0

    var presentation: LocationRefreshPresentation? {
        phase == .idle || phase == .cancelled ? nil : .init(phase: phase, deadline: deadline)
    }

    mutating func start() {
        self = LocationRefreshState(phase: .disableServices, attempt: 1)
    }

    mutating func cancel() {
        phase = .cancelled; deadline = nil; verificationBeganAt = nil
    }

    mutating func observe(servicesEnabled: Bool, airplaneEnabled: Bool?, adopted: Bool, now: Date) {
        switch phase {
        case .disableServices:
            if !servicesEnabled { phase = .countdown; deadline = now.addingTimeInterval(20) }
        case .countdown:
            guard let deadline else { return }
            if now >= deadline {
                if servicesEnabled { beginVerification(at: now) }
                else { phase = .enableServices; self.deadline = nil }
            } else if servicesEnabled {
                // An early re-enable does not satisfy the required uninterrupted 20 seconds.
                phase = .disableServices; self.deadline = nil
            }
        case .enableServices:
            if servicesEnabled { beginVerification(at: now) }
        case .verifying:
            if !servicesEnabled { phase = .disableServices; deadline = nil; verificationBeganAt = nil }
            else if adopted { phase = .succeeded; deadline = nil }
            else if let deadline, now >= deadline {
                phase = attempt == 1 ? .enableAirplane : .failed
                self.deadline = nil
            }
        case .enableAirplane:
            if airplaneEnabled == true {
                attempt = 2; verificationBeganAt = nil
                phase = servicesEnabled ? .disableServices : .countdown
                deadline = servicesEnabled ? nil : now.addingTimeInterval(20)
            }
        default: break
        }
    }

    private mutating func beginVerification(at now: Date) {
        phase = .verifying; verificationBeganAt = now; deadline = now.addingTimeInterval(5)
    }
}

import Foundation

/// How far a session got, in the order a working connection passes through.
enum SessionStage: String {
    case connecting
    case link
    case identifying
    case authenticating
    case waitingSubscription
    case streaming
    case failed
    case stopped

    var text: String {
        switch self {
        case .connecting: return L10n.text("连接中")
        case .link: return L10n.text("链路协商")
        case .identifying: return L10n.text("识别中")
        case .authenticating: return L10n.text("认证中")
        case .waitingSubscription: return L10n.text("等待订阅")
        case .streaming: return L10n.text("推流中")
        case .failed: return L10n.text("失败")
        case .stopped: return L10n.text("已停止")
        }
    }
}

/// What to start. The iOS build always talks to a virtual accessory endpoint, so the transport is
/// a factory rather than an address; tests pass a TCP or in-memory pipe here.
struct RunRequest {
    var label: String = "iPhone"
    var rate: Int = 250
    var identityDirectory: String?
    var transportComponent: AccessoryTransportComponent? = .usb
    var profile: AccessoryProfile = .standard
    var makeTransport: (() throws -> Transport)?

    var displayAddress: String { label }
}

/// One accessory session. All sessions follow the shared target.
final class RunSession {
    let id: String
    let request: RunRequest
    private let target: LocationTarget
    private let gate = NSLock()

    private var transport: Transport?
    private var link: Iap2Link?
    private var location: LocationSession?
    private var hasSigner = false
    private var error: String?
    private var running = false
    private var connecting = false
    private var closed = false

    var label: String { request.label.isEmpty ? "iPhone" : request.label }

    var isRunning: Bool { locked { running } }
    var isConnecting: Bool { locked { connecting } }
    var linkState: String { locked { link?.linkState.rawValue ?? "Idle" } }
    var authenticated: Bool { locked { location?.authenticated ?? false } }
    var subscribed: Bool { locked { location?.isSubscribed ?? false } }
    var sentPosition: LocationSession.SentPosition? { locked { location?.sentPosition } }
    var sent: Int { locked { location?.messagesPushed ?? 0 } }
    var lastError: String? { locked { error } }
    var identification: IdentificationState? { locked { location?.identification } }
    var authenticationFailed: Bool { locked { location?.authenticationFailed ?? false } }

    /// False when the session started without MFi material; authentication then cannot pass.
    var hasIdentity: Bool { locked { hasSigner } }

    var stage: SessionStage {
        gate.lock()
        defer { gate.unlock() }
        if connecting { return .connecting }
        if error != nil { return .failed }
        guard running, let session = location else { return .stopped }
        if link?.linkState != .normal { return .link }
        if session.isSubscribed { return .streaming }
        if session.authenticated { return .waitingSubscription }
        if session.identification == .accepted { return .authenticating }
        return .identifying
    }

    init(id: String, request: RunRequest, target: LocationTarget) {
        self.id = id
        self.request = request
        self.target = target
    }

    deinit {
        // Never leave a reader thread and an endpoint behind, even if the owner forgot to close.
        dispose()
    }

    /// Blocks while the endpoint is created, probed and the link starts: call it off the main thread.
    func start() {
        gate.lock()
        if running || connecting || closed {
            gate.unlock()
            return
        }
        connecting = true
        error = nil
        gate.unlock()

        var opened: Transport?
        do {
            let resolved = try IdentitySource.resolve(request.identityDirectory)
            let signer = resolved.signer
            if signer == nil {
                Log.warn(L10n.text("[\(label)] 未配置身份：链路与识别可用，认证不会通过"))
            } else {
                Log.info(L10n.text("[\(label)] 身份：\(resolved.description)，证书 \(signer?.certificate.count ?? 0) 字节"))
            }

            guard let factory = request.makeTransport else {
                throw SessionError.noTransport
            }
            opened = try factory()

            let identity = request.profile.toIdentity()
            if let component = request.transportComponent, case let .bluetooth(adapter) = component {
                Log.warn(L10n.text("[\(label)] 蓝牙地址已改写为 \(adapter.hex(separator: ":"))（实验项）"))
            }

            let newLink = Iap2Link(transport: opened!, initiate: true, role: "accessory-\(id)")
            let newLocation = LocationSession(
                link: newLink,
                target: target,
                identity: identity,
                signer: signer,
                intervalMs: request.rate,
                transportComponent: request.transportComponent
            )

            newLink.failed.add { [weak self] reason in
                guard let self else { return }
                self.gate.lock()
                self.error = reason
                self.running = false
                self.gate.unlock()
                Log.error(L10n.text("[\(self.label)] 链路中断：\(reason)"))
            }

            gate.lock()
            connecting = false
            if closed {
                gate.unlock()
                newLocation.close()
                newLink.close()
                return
            }
            transport = opened
            link = newLink
            location = newLocation
            hasSigner = signer != nil
            running = true
            gate.unlock()

            newLink.start()
            Log.ok(L10n.text("[\(label)] 已启动：\(opened?.describe ?? L10n.text("虚拟配件"))，配件身份 \(identity.serial)"))
        } catch {
            let message = error.localizedDescription
            gate.lock()
            self.error = message
            connecting = false
            gate.unlock()
            Log.error(L10n.text("[\(label)] 启动失败：\(message)"))
            opened?.close()
            dispose()
        }
    }

    func setInterval(_ intervalMs: Int) {
        locked { location }?.setInterval(intervalMs)
    }

    func stop() {
        gate.lock()
        let session = location
        let currentLink = link
        let wasActive = running || currentLink != nil
        running = false
        gate.unlock()

        guard wasActive else { return }

        // Three-step exit so the system drops this source instead of keeping the last fix.
        session?.performTeardown()
        currentLink?.sendReset()
        Thread.sleep(forTimeInterval: 0.05)

        close()
        Log.info(L10n.text("[\(label)] 已停止"))
    }

    func close() {
        gate.lock()
        closed = true
        gate.unlock()
        dispose()
    }

    private func dispose() {
        gate.lock()
        running = false
        let session = location
        let currentLink = link
        location = nil
        link = nil
        transport = nil
        gate.unlock()

        session?.close()
        currentLink?.close()
    }

    private func locked<T>(_ body: () -> T) -> T {
        gate.lock()
        defer { gate.unlock() }
        return body()
    }
}

enum SessionError: LocalizedError {
    case noTransport

    var errorDescription: String? {
        switch self {
        case .noTransport: return L10n.text("没有可用的传输层：虚拟配件端点未创建")
        }
    }
}

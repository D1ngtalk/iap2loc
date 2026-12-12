import Foundation

enum TransportError: LocalizedError {
    case closed
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .closed: return L10n.text("连接已关闭")
        case let .writeFailed(reason): return L10n.text("写入失败：\(reason)")
        }
    }
}

/// The private-framework enum values. They are undocumented and version dependent, which is why the
/// settings screen can override all three.
struct VirtualAccessoryOptions {
    /// 0 = virtual connection.
    var connectionType = 0
    /// 5 = generic transport.
    var transportType = 5
    /// 4 = iAP2.
    var protocolType = 4
    /// Compare the runtime type encodings with the ones the shim calls with before sending anything.
    var strictSignature = true
    /// Probe the endpoint from the shim before handing it over. **Off by default**: the detect
    /// marker may be exchanged only once (ios-iap2-virtual-endpoint.md §13.2). The iAP2 link runs
    /// the same exchange with a 15 s window, so a probe here would consume the echo and leave
    /// Detect waiting for a second marker that never comes. Turn it on only to diagnose a dead
    /// endpoint without starting a session.
    var probe = false
    /// Treat a missing echo as fatal. Off by default: the iAP2 link repeats the same check with a
    /// much longer window and can tell "no bytes at all" from "bytes but no marker" in the log.
    var probeRequired = false
    var probeTimeout: TimeInterval = 1.2
}

enum VirtualAccessoryError: LocalizedError {
    case unavailable(String)
    case endpointNotReady(String)

    var errorDescription: String? {
        switch self {
        case let .unavailable(reason): return L10n.text("虚拟配件不可用：\(reason)")
        case let .endpointNotReady(reason): return L10n.text("虚拟配件端点未就绪：\(reason)")
        }
    }
}

/// Namespace for the CoreAccessories shim: availability, diagnostics and endpoint creation.
enum VirtualAccessory {
    /// Creation and destruction are serialised: a previous endpoint's teardown must never overlap
    /// the next one's creation, or the UUIDs cross over.
    static let queue = DispatchQueue(label: "iap2.virtual-accessory")

    static var isAvailable: Bool { ACCEndpointAvailable() }

    static var loadError: String? { ACCEndpointLoadError() }

    static var diagnostics: String { ACCEndpointDiagnostics() }

    /// Resolves the client and opens the XPC connection before the user taps "start": the first
    /// `sharedClient` call is lazy and would otherwise be paid inside the connect flow.
    static func warmUp() {
        installLogHandler()
        guard isAvailable else { return }
        ACCEndpointWarmUp()
    }

    /// Streams the shim's per-step lines into the app log: on a device, "which call returned nil"
    /// is the only thing that tells createConnection, createEndpoint, publish and probe apart.
    static func installLogHandler() {
        ACCEndpointSetLogHandler { line in
            Log.info(L10n.text("[端点] \(line)"))
        }
    }

    static func makeTransport(options: VirtualAccessoryOptions) throws -> VirtualAccessoryTransport {
        installLogHandler()
        return try queue.sync { try VirtualAccessoryTransport(options: options) }
    }
}

/// The socketpair behind a published virtual accessory endpoint, seen as a plain byte stream.
final class VirtualAccessoryTransport: Transport {
    /// Set when the shim's probe echoed the detect marker: the link must not run Detect again.
    let markerAlreadyExchanged: Bool

    private let endpoint: ACCEndpointRef
    private let endpointUUID: String
    private let lock = NSLock()
    private var closed = false

    let describe: String

    init(options: VirtualAccessoryOptions) throws {
        guard ACCEndpointAvailable() else {
            throw VirtualAccessoryError.unavailable(ACCEndpointLoadError() ?? L10n.text("CoreAccessories 不可用"))
        }

        var error: NSError?
        guard let endpoint = ACCEndpointOpen(options.connectionType,
                                             options.transportType,
                                             options.protocolType,
                                             options.strictSignature,
                                             options.probe,
                                             options.probeRequired,
                                             options.probeTimeout,
                                             &error) else {
            throw VirtualAccessoryError.endpointNotReady(error?.localizedDescription ?? L10n.text("未知错误"))
        }

        let uuid = ACCEndpointUUID(endpoint)
        let short = uuid.isEmpty ? "unknown" : String(uuid.prefix(8))
        self.endpoint = endpoint
        self.endpointUUID = uuid
        self.markerAlreadyExchanged = ACCEndpointProbeEchoed(endpoint)
        self.describe = L10n.text("虚拟配件端点 \(short)")
    }

    func read(maxLength: Int) throws -> Bytes {
        var buffer = Bytes(repeating: 0, count: max(1, maxLength))
        while true {
            if isClosed { throw TransportError.closed }
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Int(ACCEndpointRead(endpoint, base, raw.count))
            }
            if count > 0 { return Array(buffer[0..<count]) }
            if count < 0 { throw TransportError.closed }
            // 0 means "no data in this 100 ms slice": loop and check the closed flag again.
        }
    }

    func write(_ bytes: Bytes) throws {
        guard !bytes.isEmpty else { return }
        let ok = bytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            return ACCEndpointWrite(endpoint, base, raw.count)
        }
        if !ok { throw TransportError.writeFailed(L10n.text("端点写入超时")) }
    }

    func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()

        let handle = endpoint
        VirtualAccessory.queue.sync {
            ACCEndpointClose(handle)
        }
    }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }
}

import Foundation

/// The byte pipe the link layer drives. A Bluetooth RFCOMM stream, a TCP socket for tests, or the
/// socketpair behind the virtual accessory endpoint.
protocol Transport: AnyObject {
    var describe: String { get }
    /// True when the transport already exchanged the detect marker on its own (the shim's optional
    /// probe). The link must then skip Detect and go straight to SYN: a second Detect would wait
    /// for an echo that was already consumed (ios-iap2-virtual-endpoint.md §13.2).
    var markerAlreadyExchanged: Bool { get }
    /// Blocks until some bytes arrive. Returns an empty array when the peer closed the stream.
    func read(maxLength: Int) throws -> Bytes
    func write(_ bytes: Bytes) throws
    func close()
}

extension Transport {
    var markerAlreadyExchanged: Bool { false }
}

enum LinkState: String {
    case detect = "Detect"
    case negotiate = "Negotiate"
    case normal = "Normal"
    case dead = "Dead"
}

/// iAP2 link layer: detect marker, rate negotiation, sequence/acknowledge, retransmission and
/// control-session (CSM) framing. A port of Protocol/Iap2Link.cs.
final class Iap2Link {
    static let sessionControl = 10

    private static let controlAck = 0x40
    private static let controlRetransmit = 0x20
    private static let controlSync = 0x80
    private static let controlReset = 0x10

    static let marker: Bytes = [0xFF, 0x55, 0x02, 0x00, 0xEE, 0x10]

    // version, maxOutgoing, maxLength (65535), timeout (4000 ms), retries, then session TLVs.
    static let syncPayload: Bytes = [1, 4, 255, 255, 15, 160, 1, 244, 4, 3, 10, 0, 2, 11, 2, 1, 12, 1, 2]

    private let transport: Transport
    private let initiate: Bool
    let role: String

    private let gate = NSRecursiveLock()
    private var reader: Thread?
    private var timer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "iap2.tick")

    private struct Pending {
        var sequence: Int
        var session: Int
        var data: Bytes
        var sentAt: Int64
        var retries: Int
    }

    private struct Queued {
        var onWritten: (() -> Void)?
        var session: Int
        var data: Bytes
    }

    private var pending: [Pending] = []
    private var queue: [Queued] = []
    private var outOfOrder: [Int: Queued] = [:]

    private var readBuffer: Bytes = []
    private var csmBuffer: Bytes = []

    private var state: LinkState = .detect
    private var started = false
    private var sequence = 0
    private var acknowledge = 0
    private var maxOutgoing = 4
    private var maxLength = 4000
    private var timeoutMs: Int64 = 500
    private var maxRetries = 4
    private var startedAt: Int64 = 0
    private var lastMarkerAt: Int64 = 0
    private var lastSyncAt: Int64 = 0
    private var disposed = false

    private(set) var bytesIn = 0
    private(set) var bytesOut = 0
    private(set) var csmMessages = 0

    let csmReceived = Event<CsmMessage>()
    let ready = Event<Void>()
    let failed = Event<String>()

    var linkState: LinkState {
        gate.lock()
        defer { gate.unlock() }
        return state
    }

    init(transport: Transport, initiate: Bool, role: String) {
        self.transport = transport
        self.initiate = initiate
        self.role = role
        if transport.markerAlreadyExchanged {
            // The marker is gone from the stream, so Detect has nothing left to wait for.
            state = .negotiate
        }
        startTimer()
    }

    deinit {
        timer?.cancel()
        timer = nil
    }

    func start() {
        gate.lock()
        started = true
        startedAt = Monotonic.millis()
        if initiate {
            do {
                if state == .detect {
                    try writeRaw(Iap2Link.marker)
                    lastMarkerAt = startedAt
                } else {
                    // The transport already exchanged the marker; open the negotiation directly.
                    try sendSync()
                    lastSyncAt = startedAt
                }
            } catch {
                failLocked("transport write failed: \(error.localizedDescription)")
                gate.unlock()
                return
            }
        }
        gate.unlock()

        let thread = Thread { [weak self] in self?.readLoop() }
        thread.name = "iap2-rx-\(role)"
        thread.stackSize = 512 * 1024
        reader = thread
        thread.start()
    }

    func send(_ messageId: Int, _ parameters: Bytes...) {
        send(messageId, parameters: parameters)
    }

    func send(_ messageId: Int, parameters: [Bytes], onWritten: (() -> Void)? = nil) {
        sendRaw(Csm.encode(messageId, parameters: parameters), session: Iap2Link.sessionControl, onWritten: onWritten)
    }

    /// Best-effort variant used while tearing an accessory down: one attempt, no queuing, no waiting.
    func sendOnce(_ messageId: Int, parameters: [Bytes]) {
        gate.lock()
        defer { gate.unlock() }
        guard state == .normal else { return }

        let data = Csm.encode(messageId, parameters: parameters)
        let chunkSize = max(64, maxLength - 10)
        var offset = 0
        while offset < data.count {
            let size = min(chunkSize, data.count - offset)
            sequence = (sequence + 1) & 0xFF
            do {
                try writePacket(Iap2Link.controlAck, sequence, acknowledge, Iap2Link.sessionControl,
                                Array(data[offset..<(offset + size)]))
            } catch {
                Log.trace("[\(role)] best-effort send failed: \(error.localizedDescription)")
                return
            }
            offset += size
        }
    }

    func sendRaw(_ data: Bytes, session: Int, onWritten: (() -> Void)? = nil) {
        gate.lock()
        defer { gate.unlock() }
        guard state != .dead else {
            Log.warn("[\(role)] cannot send: the iAP2 link is closed")
            return
        }
        do {
            try sendRawLocked(data, session: session, onWritten: onWritten)
        } catch {
            failLocked("transport write failed: \(error.localizedDescription)")
        }
    }

    /// Sends a link reset without waiting: the last frame of the teardown sequence.
    func sendReset() {
        gate.lock()
        defer { gate.unlock() }
        guard state == .normal else { return }
        do {
            try writePacket(Iap2Link.controlReset, sequence, acknowledge, 0, nil)
        } catch {
            Log.trace("[\(role)] reset failed: \(error.localizedDescription)")
        }
    }

    func close() {
        gate.lock()
        if disposed {
            gate.unlock()
            return
        }
        disposed = true
        state = .dead
        gate.unlock()

        timer?.cancel()
        timer = nil
        transport.close()
    }

    // MARK: - Sending

    private func sendRawLocked(_ data: Bytes, session: Int, onWritten: (() -> Void)? = nil) throws {
        let chunkSize = max(64, maxLength - 10)
        var offset = 0
        while offset < data.count {
            let size = min(chunkSize, data.count - offset)
            // Only the final fragment completes a frame. Retries must not rewind the reported position.
            queue.append(Queued(onWritten: offset + size == data.count ? onWritten : nil,
                                session: session, data: Array(data[offset..<(offset + size)])))
            offset += size
        }
        try flush()
    }

    private func flush() throws {
        guard state == .normal else { return }
        while !queue.isEmpty && pending.count < maxOutgoing {
            let item = queue.removeFirst()
            sequence = (sequence + 1) & 0xFF
            try writePacket(Iap2Link.controlAck, sequence, acknowledge, item.session, item.data)
            item.onWritten?()
            pending.append(Pending(sequence: sequence, session: item.session, data: item.data,
                                   sentAt: Monotonic.millis(), retries: 0))
        }
    }

    private func sendAck() throws {
        try writePacket(Iap2Link.controlAck, sequence, acknowledge, 0, nil)
    }

    private func sendSync() throws {
        lastSyncAt = Monotonic.millis()
        try writePacket(Iap2Link.controlSync, sequence, acknowledge, 0, Iap2Link.syncPayload)
    }

    private func writePacket(_ control: Int, _ sequence: Int, _ acknowledge: Int, _ session: Int, _ payload: Bytes?) throws {
        let length = payload == nil ? 9 : (payload?.count ?? 0) + 10
        var packet = Bytes(repeating: 0, count: length)
        packet[0] = 0xFF
        packet[1] = 0x5A
        packet[2] = UInt8((length >> 8) & 0xFF)
        packet[3] = UInt8(length & 0xFF)
        packet[4] = UInt8(control & 0xFF)
        packet[5] = UInt8(sequence & 0xFF)
        packet[6] = UInt8(acknowledge & 0xFF)
        packet[7] = UInt8(session & 0xFF)
        packet[8] = Iap2Link.checksum(packet, 0, 8)

        if let payload {
            for (index, byte) in payload.enumerated() { packet[9 + index] = byte }
            packet[length - 1] = Iap2Link.checksum(payload, 0, payload.count)
        }

        try writeRaw(packet)
    }

    private func writeRaw(_ data: Bytes) throws {
        try transport.write(data)
        bytesOut += data.count
    }

    // MARK: - Receiving

    private func readLoop() {
        while true {
            let chunk: Bytes
            do {
                chunk = try transport.read(maxLength: 8192)
            } catch {
                fail("transport read failed: \(error.localizedDescription)")
                return
            }

            if chunk.isEmpty {
                fail("transport closed by the peer")
                return
            }

            gate.lock()
            bytesIn += chunk.count
            readBuffer.append(contentsOf: chunk)
            do {
                try process()
                gate.unlock()
            } catch {
                gate.unlock()
                // A failed write while answering must end the link, not the reader thread.
                fail("transport write failed: \(error.localizedDescription)")
                return
            }
        }
    }

    private func startsWithMarker() -> Bool {
        guard readBuffer.count >= Iap2Link.marker.count else { return false }
        for (index, byte) in Iap2Link.marker.enumerated() where readBuffer[index] != byte {
            return false
        }
        return true
    }

    private func process() throws {
        if state == .detect {
            if readBuffer.count < Iap2Link.marker.count { return }
            if !startsWithMarker() {
                failLocked("the device did not answer the iAP2 detect marker (first bytes: " +
                           Array(readBuffer.prefix(8)).hex + ")")
                return
            }

            consumeRead(Iap2Link.marker.count)
            if !initiate {
                // The peer opened the conversation; answer with our own marker before negotiating.
                try writeRaw(Iap2Link.marker)
            }

            state = .negotiate
            startedAt = Monotonic.millis()
            Log.trace("[\(role)] marker exchanged, negotiating")
            try sendSync()
        }

        while state != .dead && readBuffer.count >= 9 {
            if startsWithMarker() {
                consumeRead(Iap2Link.marker.count)
                continue
            }

            if readBuffer.u8(0) != 0xFF || readBuffer.u8(1) != 0x5A {
                consumeRead(1)
                continue
            }

            let length = readBuffer.u16(2)
            if length < 9 {
                failLocked("invalid iAP2 packet length \(length)")
                return
            }

            if readBuffer.count < length { return }

            let packet = Array(readBuffer[0..<length])
            consumeRead(length)
            try handle(packet)
        }
    }

    private func handle(_ packet: Bytes) throws {
        guard Iap2Link.checksumIsZero(packet, 0, 9) else {
            Log.trace("[\(role)] header checksum mismatch, dropped")
            return
        }

        let payloadLength = packet.count - 10
        if payloadLength > 0 && !Iap2Link.checksumIsZero(packet, 9, payloadLength + 1) {
            Log.trace("[\(role)] payload checksum mismatch, dropped")
            return
        }

        let control = packet.u8(4)
        let sequence = packet.u8(5)
        let acknowledge = packet.u8(6)
        let session = packet.u8(7)
        let payload: Bytes? = payloadLength > 0 ? packet.sub(9, 9 + payloadLength) : nil

        Log.trace("[\(role)] rx ctrl=0x" + String(format: "%02X", control) +
                  " seq=\(sequence) ack=\(acknowledge) sid=\(session) len=\(max(0, payloadLength))")

        if control & Iap2Link.controlReset != 0 {
            failLocked("the device reset the iAP2 link")
            return
        }

        if control & Iap2Link.controlSync != 0 {
            guard let payload, payload.count >= 10, payload[0] == 1 else {
                failLocked("invalid iAP2 sync parameters")
                return
            }

            maxOutgoing = min(64, max(1, payload.u8(1)))
            maxLength = max(64, payload.u16(2))
            timeoutMs = Int64(max(50, payload.u16(4)))
            if payload.count > 8 { maxRetries = max(1, payload.u8(8)) }

            self.acknowledge = sequence
            try sendAck()
            Log.trace("[\(role)] sync: outgoing=\(maxOutgoing) len=\(maxLength) timeout=\(timeoutMs)")
        }

        if control & Iap2Link.controlAck != 0 {
            completePending(acknowledge)
            if state == .negotiate {
                state = .normal
                Log.trace("[\(role)] link ready")
                ready.raise(())
            }
            try flush()
        }

        if control & Iap2Link.controlRetransmit != 0, let payload {
            for missing in payload {
                if let entry = pending.first(where: { $0.sequence == Int(missing) }) {
                    try writePacket(Iap2Link.controlAck, entry.sequence, self.acknowledge, entry.session, entry.data)
                }
            }
            return
        }

        // A data packet carries the ACK flag and a payload: it is delivered only when the ACK bit
        // is the only flag set, which is what `control & ~ACK == 0` means.
        if (control & ~Iap2Link.controlAck) == 0, let payload {
            try acceptSequence(sequence, session: session, payload: payload)
        }
    }

    private func acceptSequence(_ sequence: Int, session: Int, payload: Bytes) throws {
        let distance = (sequence - acknowledge) & 0xFF
        if distance == 1 {
            acknowledge = sequence
            try deliver(session, payload)

            while let next = outOfOrder.removeValue(forKey: (acknowledge + 1) & 0xFF) {
                acknowledge = (acknowledge + 1) & 0xFF
                try deliver(next.session, next.data)
            }

            try sendAck()
        } else if distance >= 2 && distance <= 127 && outOfOrder.count < 64 {
            outOfOrder[sequence] = Queued(session: session, data: payload)
            var missing: Bytes = []
            var expected = (acknowledge + 1) & 0xFF
            while expected != sequence {
                missing.append(UInt8(expected))
                expected = (expected + 1) & 0xFF
            }
            try writePacket(Iap2Link.controlRetransmit, self.sequence, acknowledge, 0, missing)
        }
    }

    private func deliver(_ session: Int, _ payload: Bytes) throws {
        guard session == Iap2Link.sessionControl else { return }

        csmBuffer.append(contentsOf: payload)

        while csmBuffer.count >= 6 {
            if csmBuffer.u8(0) != 0x40 || csmBuffer.u8(1) != 0x40 {
                failLocked("control session lost the 0x4040 marker")
                return
            }

            let length = csmBuffer.u16(2)
            if length < 6 {
                failLocked("invalid control message length \(length)")
                return
            }

            if csmBuffer.count < length { return }

            let messageId = csmBuffer.u16(4)
            let parameters: [Int: Bytes]
            do {
                parameters = try Csm.parseParams(csmBuffer, start: 6, count: length - 6)
            } catch {
                failLocked("invalid control parameters: \(error.localizedDescription)")
                return
            }

            csmBuffer.removeFirst(length)
            csmMessages += 1
            csmReceived.raise(CsmMessage(messageId: messageId, parameters: parameters))
        }
    }

    private func completePending(_ acknowledge: Int) {
        pending.removeAll { ((acknowledge - $0.sequence) & 0xFF) < 128 }
    }

    // MARK: - Timer

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        gate.lock()
        defer { gate.unlock() }
        guard started, state != .dead, !disposed else { return }

        let now = Monotonic.millis()
        do {
            switch state {
            case .detect:
                if now - startedAt > 15_000 {
                    failLocked("iAP2 detect timed out after receiving \(bytesIn) bytes")
                    return
                }
                if initiate && now - lastMarkerAt > 1_000 {
                    try writeRaw(Iap2Link.marker)
                    lastMarkerAt = now
                }

            case .negotiate:
                if now - startedAt > 20_000 {
                    failLocked("iAP2 negotiation timed out")
                    return
                }
                if now - lastSyncAt > 500 { try sendSync() }

            case .normal:
                for index in pending.indices {
                    guard now - pending[index].sentAt >= timeoutMs else { continue }
                    pending[index].retries += 1
                    if pending[index].retries > maxRetries {
                        failLocked("iAP2 acknowledge timed out")
                        return
                    }
                    pending[index].sentAt = now
                    try writePacket(Iap2Link.controlAck, pending[index].sequence, acknowledge,
                                    pending[index].session, pending[index].data)
                }

            case .dead:
                break
            }
        } catch {
            failLocked("transport write failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Errors

    /// Fails while the caller already holds `gate`.
    private func failLocked(_ reason: String) {
        if state == .dead { return }
        state = .dead
        failed.raise(reason)
    }

    private func fail(_ reason: String) {
        gate.lock()
        let first = state != .dead
        state = .dead
        gate.unlock()
        if first { failed.raise(reason) }
    }

    // MARK: - Helpers

    private func consumeRead(_ count: Int) {
        guard count > 0 else { return }
        if count >= readBuffer.count {
            readBuffer.removeAll(keepingCapacity: true)
        } else {
            readBuffer.removeFirst(count)
        }
    }

    static func checksum(_ data: Bytes, _ offset: Int, _ count: Int) -> UInt8 {
        var sum = 0
        for index in 0..<count { sum += Int(data[offset + index]) }
        return UInt8((-(sum & 0xFF)) & 0xFF)
    }

    private static func checksumIsZero(_ data: Bytes, _ offset: Int, _ count: Int) -> Bool {
        var sum = 0
        for index in 0..<count { sum += Int(data[offset + index]) }
        return (sum & 0xFF) == 0
    }
}

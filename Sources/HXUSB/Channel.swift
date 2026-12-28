import Foundation

/// One of the connections to the unit that share its endpoints (web/flasher.js, Channel). HX Edit opens two: requests,
/// and notifications. Messages carry the sender's running byte count as an acknowledgement; each side leaves at most
/// `window` bytes unacknowledged and sends a heartbeat every second.
///
/// Blocking, for one thread: the unit is only heard while something here waits for it.
final class Channel {
    private static let maxPayload = 496, window = 512, heartbeat = 1.0
    private static let hostBase: UInt32 = 0x1000
    private enum Kind { static let connect: UInt8 = 0x28, data: UInt8 = 0x18 }
    private enum Flag { static let close: UInt16 = 0x02, data: UInt16 = 0x04, ack: UInt16 = 0x08, heartbeat: UInt16 = 0x10 }

    private let link: USBLink, hostPort: UInt16, unitPort: UInt16
    private unowned var sibling: Channel?
    private var seq: UInt8 = 0, unitBase: UInt32 = 0x200
    private var sent = 0, acked = 0, received: UInt32 = 0, lastWrite = ContinuousClock.now
    private var connected = false, closed = false
    private(set) var buffer: [UInt8] = []

    init(_ link: USBLink, hostPort: UInt16, unitPort: UInt16) {
        self.link = link; self.hostPort = hostPort; self.unitPort = unitPort
    }
    static func pair(_ a: Channel, _ b: Channel) { a.sibling = b; b.sibling = a }

    private func write(_ flags: UInt16, _ payload: ArraySlice<UInt8> = []) throws {
        var m = LE.bytes(UInt16(8 + payload.count)) + [0, Kind.data] + LE.bytes(hostPort) + LE.bytes(unitPort)
        m += [0, seq, UInt8(flags >> 8), UInt8(flags & 0xff)] + LE.bytes(Self.hostBase &+ received)
        m += payload
        while m.count % 4 != 0 { m.append(0) }
        seq &+= 1
        try link.write(m)
        lastWrite = .now
    }

    /// Takes in one packet, if one comes in time, and keeps both connections acknowledged and alive.
    func pump(_ seconds: TimeInterval) throws {
        if let p = try link.read(within: seconds) {
            var o = 0
            while o + 16 <= p.count {
                let length = Int(LE.u16(p, o)), from = LE.u16(p, o + 4), end = min(p.count, o + 8 + length)
                guard length >= 8 else { break }
                let target = sibling.flatMap { $0.unitPort == from ? $0 : nil } ?? self
                try target.handle(kind: p[o + 3], flags: UInt16(p[o + 10]) << 8 | UInt16(p[o + 11]), ack: LE.u32(p, o + 12), p[(o + 16)..<max(o + 16, end)])
                o += (8 + length + 3) & ~3
            }
        }
        try beat()
        try sibling?.beat()
    }
    private func handle(kind: UInt8, flags: UInt16, ack: UInt32, _ payload: ArraySlice<UInt8>) throws {
        if kind == Kind.connect {
            guard payload.count >= 4 else { throw USBError.unexpected("The unit's connect answer is too short.") }
            unitBase = LE.u32(Array(payload), 0)
            connected = true
        }
        guard kind == Kind.data else { return }
        let count = Int(ack &- unitBase)
        if count <= sent { acked = max(acked, count) }
        if flags & Flag.close != 0 { closed = true }
        if !payload.isEmpty {
            buffer += payload
            received &+= UInt32(payload.count)
            try write(Flag.ack)
        }
    }
    private func beat() throws {
        if connected, !closed, .now - lastWrite > .seconds(Self.heartbeat) { try write(Flag.heartbeat) }
    }

    func open() throws {
        try link.write(LE.bytes(UInt16(0x0c)) + [0, Kind.connect] + LE.bytes(hostPort) + LE.bytes(unitPort) + [0, 0, 0, 2, 0, 1, 0, 0x21, 0, 0x10, 0, 0])
        lastWrite = .now
        seq = 2
        let deadline = ContinuousClock.now + .seconds(5)
        while !connected {
            if .now > deadline { throw USBError.silent("The unit didn't answer the connect message") }
            try pump(0.1)
        }
    }

    func send(_ data: [UInt8]) throws {
        var rest = data[...]
        while !rest.isEmpty {
            let chunk = rest.prefix(Self.maxPayload), deadline = ContinuousClock.now + .seconds(10)
            while sent - acked + chunk.count > Self.window {
                if closed { throw USBError.refused("The unit closed the connection.") }
                if .now > deadline { throw USBError.silent("The unit stopped acknowledging") }
                try pump(0.02)
            }
            sent += chunk.count
            try write(Flag.data, chunk)
            rest = rest.dropFirst(chunk.count)
        }
    }

    func receive(_ n: Int, within seconds: TimeInterval) throws -> [UInt8] {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while buffer.count < n {
            if closed { throw USBError.refused("The unit closed the connection.") }
            if .now > deadline { throw USBError.silent("No reply from the unit") }
            try pump(0.02)
        }
        defer { buffer.removeFirst(n) }
        return Array(buffer.prefix(n))
    }

    /// Says goodbye and waits a moment for the unit's own; it may already be gone.
    func close() {
        guard connected, !closed else { return }
        do {
            try write(Flag.close)
            let deadline = ContinuousClock.now + .seconds(1)
            while !closed, .now < deadline { try pump(0.05) }
        } catch { closed = true }
    }
}

enum LE {
    static func bytes<T: FixedWidthInteger>(_ x: T) -> [UInt8] { withUnsafeBytes(of: x.littleEndian, Array.init) }
    static func u16(_ b: [UInt8], _ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 { UInt32(u16(b, o)) | UInt32(u16(b, o + 2)) << 16 }
}

import Foundation
@testable import HXCore
@testable import HXUSB

/// The unit's side of the conversation, as docs/hxedit-preset-format.md and web/flasher.js describe it. It holds the
/// other side to the rules: the window, the sequence, and which requests there are.
final class FakeUnit: USBLink, @unchecked Sendable {
    private struct Conversation { var hostPort: UInt16, received = 0, unacked = 0, stream: [UInt8] = [], waiting: [UInt8] = [], service: UInt8? = nil, seq: UInt8 = 2 }
    private static let base: UInt32 = 0x5000

    var presets: [Int: (name: String, blob: [UInt8])] = [:]
    /// Sent before anything else, as leftovers of an earlier session.
    var leftovers: [[UInt8]] = []
    /// The first connection's answer to choosing the notification service.
    var badServiceAnswer = false
    /// This answer, counting from 0, is missing its beginning.
    var cutAnswer: Int?
    var silent = false, unplugAfter = Int.max
    /// How many of the next writes it scrambles, and whether it says when it has stored one.
    var scrambles = 0, saysDone = true
    var loaded = 2
    /// What it plays, when that isn't what the slot holds.
    var playing: [UInt8]?
    var refusesChanges = false
    /// The unit's own settings, by HX Edit's numbers.
    var settings: [Int: MPValue] = [0: .bool(true), 2: .bool(false), 3: .bool(true), 80: .bool(false)]
    /// Its IR slots, and everything written to them. One of silence, to begin with.
    var irs: [Int: (name: String, samples: [UInt8])] = [1: ("Cab é", Array(repeating: 0, count: 8192))]
    var irWrites: [(slot: Int, samples: [UInt8])] = []
    /// As the real one does: no places for the split and merge while path B is empty.
    var playingBytes: [UInt8] {
        let b = playing ?? presets[loaded]!.blob
        guard var p = try? PresetBlob(b), (try? p.body()[0]?[21]) == .int(0) else { return b }
        try! p.set([0, 22, 11, 20, 15, 13], to: 0)
        try! p.set([0, 22, 21, 20, 17, 13], to: 0)
        return p.bytes
    }
    /// Where its first expression pedal is, once it has one: what that does shows in what it plays, and is stored with it.
    var pedal: Double? { didSet { followPedal() } }
    private func followPedal() {
        guard let pedal, let before = playing ?? presets[loaded]?.blob, var p = try? PresetBlob(before), let body = try? p.body() else { return }
        for (i, e) in (body[4]?[1]?.array ?? []).enumerated() {
            guard let c = e[1], let pos = c[5]?.int else { continue }
            if c[4] == .int(0), let k = c[6]?[29]?.int, let lo = c[2]?.number, let hi = c[3]?.number {
                try! p.set([0, 22, pos, 20, 11, 4, k], to: .float(lo + (hi - lo) * pedal))
            } else if c[4] == .int(2), let at = c[9]?.int, c[11]?.bool != (pedal * 100 > Double(at)) {
                try! p.set([4, 1, i, 1, 11], to: .bool(pedal * 100 > Double(at)))
                try! p.set([0, 22, pos, 20, 10], to: .bool(body[0]?[22]?[pos]?[20]?[10] != .bool(true)))
            }
        }
        if p.bytes != before { playing = p.bytes }
    }
    private var loading: (slot: Int, left: Int)?
    /// What it plays changes a little before the slot it says it plays.
    private func goOnLoading() {
        guard let (slot, left) = loading else { return }
        loading = left == 0 ? nil : (slot, left - 1)
        if left == 1 { playing = presets[slot]!.blob }
        if left == 0 { loaded = slot; playing = nil; followPedal(); announce(4, .dict([107: .int(0), 108: .int(slot)])) }
    }
    /// Someone at the unit itself.
    func change(_ path: [Int], to v: MPValue) {
        var p = try! PresetBlob(playing ?? presets[loaded]!.blob)
        try! p.set(path, to: v)
        playing = p.bytes
    }
    /// Keeps what is on in the snapshot it leaves, and the knobs it moves, and takes the other's.
    func goTo(snapshot k: Int) {
        var p = try! PresetBlob(playing ?? presets[loaded]!.blob)
        let body = try! p.body(), old = body[10]![6]!.int!
        for (pos, b) in body[0]![22]!.array!.enumerated() where (b[19] == .int(6) || b[19] == .int(7)) && body[10]?[13]?[pos] != .bool(false) {
            try! p.set([10, 10, old, 3, pos, 1], to: b[20]![10]!)
            try! p.set([0, 22, pos, 20, 10], to: body[10]![10]![k]![3]![pos]![1]!)
        }
        for list in body[4]!.array! {
            for e in list.array ?? [] {
                guard let c = e[1], c[4] == .int(0), let id = e[0], let pos = c[5]?.int, let knob = c[6]?[29]?.int else { continue }
                for (j, v) in body[10]![10]![k]![2]!.array!.enumerated() where v[1] == id {
                    try! p.set([10, 10, old, 2, j, 2], to: body[0]![22]![pos]![20]![11]![4]![knob]!)
                    try! p.set([0, 22, pos, 20, 11, 4, knob], to: v[2]!)
                }
            }
        }
        try! p.set([10, 6], to: .int(k))
        playing = p.bytes
        announce(46, .dict([92: .int(k)]))
    }
    func announce(_ kind: Int, _ data: MPValue) { message(0x03F0, 4, .dict([105: .int(kind), 106: .dict([68: .int(1), 106: data])])) }
    /// Sends the payload in pieces of this size.
    var piece = 496

    private(set) var written: [[UInt8]] = [], problems: [String] = [], closed = false, requests: [Int] = []
    private var isStoring = false
    private var open: [UInt16: Conversation] = [:], out: [[UInt8]] = []

    func write(_ p: [UInt8]) throws {
        if written.count >= unplugAfter { throw USBError.unplugged }
        written.append(p)
        guard p.count >= 16, p.count % 4 == 0, p.count <= 512 else { return problems.append("a packet of \(p.count) bytes") }
        let length = Int(LE.u16(p, 0)), host = LE.u16(p, 4), port = LE.u16(p, 6), flags = p[11]
        if p[3] == 0x28 {
            open[port] = Conversation(hostPort: host)
            sent[port] = 0
            closed = false
            if !silent { packet(port, kind: 0x28, flags: 0, LE.bytes(Self.base)) }
            return
        }
        guard var c = open[port], c.hostPort == host else { return problems.append("data before connecting") }
        if p[9] != c.seq { problems.append("sequence \(p[9]), not \(c.seq)") }
        c.seq &+= 1
        let sentByUs = Int(LE.u32(p, 12) &- 0x1000)
        c.unacked = min(c.unacked, max(0, sent[port, default: 0] - sentByUs))
        let payload = p[16..<(8 + length)]
        c.received += payload.count
        c.stream += payload
        open[port] = c
        if flags & 0x02 != 0 { packet(port, kind: 0x18, flags: 0x02, []); open[port] = nil; return }
        if flags & 0x04 != 0 {
            if !payload.isEmpty { packet(port, kind: 0x18, flags: 0x08, []) }
            answer(port)
        }
        flush(port)
    }
    private var sent: [UInt16: Int] = [:]

    private func packet(_ port: UInt16, kind: UInt8, flags: UInt8, _ payload: [UInt8]) {
        guard let c = open[port] else { return }
        var m = LE.bytes(UInt16(8 + payload.count)) + [0, kind] + LE.bytes(port) + LE.bytes(c.hostPort) + [0, 0, 0, flags]
        m += LE.bytes(Self.base &+ UInt32(c.received)) + payload
        while m.count % 4 != 0 { m.append(0) }
        out.append(m)
    }
    private func say(_ port: UInt16, _ data: [UInt8]) { open[port]!.waiting += data; flush(port) }
    /// Sends what fits in the window; the rest goes when this side acknowledges.
    private func flush(_ port: UInt16) {
        while let c = open[port], !c.waiting.isEmpty {
            let n = min(piece, c.waiting.count)
            guard c.unacked + n <= 512 else { return }
            packet(port, kind: 0x18, flags: 0x04, Array(c.waiting.prefix(n)))
            open[port]!.waiting.removeFirst(n)
            open[port]!.unacked += n
            sent[port, default: 0] += n
        }
    }

    private func answer(_ port: UInt16) {
        if open[port]!.service == nil {
            guard open[port]!.stream.count >= 9 else { return }
            let s = Array(open[port]!.stream.prefix(9))
            open[port]!.stream.removeFirst(9)
            guard s == [1, 0, s[2], 0, 1, 0, 0, 0, s[2]], s[2] == (port == 0x03EF ? 2 : 4) else { return problems.append("service \(s)") }
            open[port]!.service = s[2]
            say(port, badServiceAnswer && port == 0x03F0 ? [1, 0, 4, 0, 9, 9, 9, 9, 9] : [0, 0, s[2], 0, 1, 0, 0, 0, s[2]])
        }
        while let c = open[port], c.stream.count >= 8, c.stream.count >= 8 + Int(LE.u32(c.stream, 4)) {
            let type = LE.u16(c.stream, 2), n = Int(LE.u32(c.stream, 4)), body = Array(c.stream[8..<8 + n])
            open[port]!.stream.removeFirst(8 + n)
            guard let m = try? MessagePack.decode(body).value, let id = m[102]?.int, let op = m[100]?.int else { problems.append("not a request"); continue }
            requests.append(op)
            if type == 6 { goOnLoading() }
            func reply(_ status: Int, _ v: MPValue, _ type: UInt16 = 2) { message(port, type, .dict([102: .int(id), 103: .int(status), 104: v])) }
            let slot = m[101]?[108]?.int
            switch (type, op) {
            case (2, 1):
                message(port, 2, .dict([102: .int(3), 103: .int(0), 104: .raw([1])]))        // someone else's answer
                reply(0, .array((0..<128).map { i in
                    .map([MPPair(key: .int(i), value: .dict([109: .cString(presets[i]?.name ?? "New Preset"), 123: .bool(false)]))])
                }))
            case (2, 4): reply(1, .null); reply(0, presets[slot!].map { .raw($0.blob) } ?? .null)
            case (2, 13):
                reply(0, .array((irs[2] == nil ? [.dict([112: .int(1), 109: .cString(""), 104: .cString("")])] : [])
                    + irs.sorted { $0.key < $1.key }.map { .dict([112: .int($0.key - 1), 109: .cString($0.value.name), 104: .cString(SlotCapture.md5($0.value.samples))]) }))
            case (2, 11): message(port, 10240, .dict([102: .int(id), 103: .int(0), 104: .raw(irs[m[101]![112]!.int! + 1]!.samples)]))
            case (2, 9):
                let a = m[101]!, b = a[110]!.bytes!, slot = a[112]!.int! + 1
                let sum = stride(from: 0, to: b.count, by: 4).reduce(UInt32(0)) { $0 &+ LE.u32(b, $1) }
                if a[113] != .int(Int(sum)) || a[114] != .int(1) || a[115] != .int(3) || a[125] != .int(0) { problems.append("an IR's fields") }
                irs[slot] = (a[109]!.text!, b)
                irWrites.append((slot, b))
                reply(1, .null)
            case (2, 10):
                let a = m[101]!, slot = a[112]!.int! + 1
                if irs[slot] == nil { problems.append("renaming an empty IR slot") }
                irs[slot]?.name = a[109]!.text!
                reply(1, .null)
            case (2, 15):
                if irs.removeValue(forKey: m[101]![112]!.int! + 1) == nil { problems.append("deleting an empty IR slot") }
                reply(0, .null)
            case (6, 22): message(port, 4, .dict([105: .int(9), 106: .dict([102: .int(id), 103: .int(0), 104: .raw(playingBytes)])]))
            case (6, 23): reply(0, .dict([107: .int(0), 108: .int(loaded), 109: .cString(presets[loaded]!.name)]), 6)
            case (6, 24): reply(0, .dict([118: m[101]![118]!, 119: settings[m[101]![118]!.int!]!]), 6)
            case (6, 25) where refusesChanges: reply(3, .null)
            case (6, 25):
                let a = m[101]!
                if a[119]?.bool == nil || settings[a[118]!.int!] == nil { problems.append("a setting's fields") }
                settings[a[118]!.int!] = a[119]!
                announce(22, .dict([118: a[118]!, 119: a[119]!]))
                reply(0, .null)
            case (6, 85): reply(0, .raw(MessagePack.encode(.dict([0: .array([.dict([157: .float(1)])]), 1: .null, 2: .array(settings.sorted { $0.key < $1.key }.map { .dict([$0.key: $0.value]) }), 4: .null]))), 6)
            case (2, 255):
                if isStoring { problems.append("255 twice") }
                isStoring = true
                reply(0, .null)
            case (2, 8):
                let a = m[101]!
                if !isStoring { problems.append("a write without 255") }
                if a[107] != .int(0) || a[123] != .bool(false) || a[124] != .bool(false) || a[125] != .int(0) { problems.append("a write's fields") }
                var b = a[110]!.bytes!
                if scrambles > 0 { scrambles -= 1; b[0] ^= 0xff }
                presets[slot!] = (a[109]!.text!, b)
                reply(1, .null)
                func note(_ id: Int) { message(0x03F0, 4, .dict([105: .int(5), 106: .dict([102: .int(id), 103: .int(0), 104: .null])])) }
                note(7)                                         // another one first
                if saysDone { note(id) }
            case (6, 30) where refusesChanges, (6, 41) where refusesChanges: reply(3, .null)
            case (6, 30):
                let a = m[101]!
                if a[29] != .bool(true) || a[26] != .int(0) { problems.append("a knob's fields") }
                change([0, 22, a[98]!.int!, 20, 11, 4, a[28]!.int!], to: a[119]!)
                reply(0, .null)
            case (6, 41):
                change([0, 22, m[101]![98]!.int!, 20, 10], to: m[101]![59]!)
                reply(0, .null)
            case (6, 21) where refusesChanges: reply(3, .null)
            case (6, 21):
                // as the real one (2027-01-01): it says it's done on the other connection
                playing = m[101]![110]!.bytes!
                followPedal()
                reply(1, .null)
                message(0x03F0, 4, .dict([105: .int(20), 106: .dict([102: .int(id), 103: .int(0), 104: .null])]))
            case (6, 88): goTo(snapshot: m[101]![92]!.int!); reply(0, .null)
            case (6, 89):
                var p = try! PresetBlob(playing ?? presets[loaded]!.blob)
                try! p.replace([10, 10, m[101]![92]!.int!, 4], with: m[101]![109]!)
                playing = p.bytes
                reply(0, .null)
            case (6, 71):
                if slot != loaded { problems.append("saved in another slot") }
                presets[loaded] = (m[101]![109]!.text!, playing ?? presets[loaded]!.blob)
                reply(0, .null)
            case (2, 254):
                if !isStoring { problems.append("254 without 255") }
                isStoring = false
                reply(0, .null)
            case (6, 20):
                // as the real one (2026-12-27): done at once, but it takes 0.4 s to change, and says so
                reply(0, .null)
                loading = (slot!, 5)
                announce(8, .dict([107: .int(0), 108: .int(slot!)]))
            default: problems.append("request \(op), type \(type)")
            }
        }
    }
    private func message(_ port: UInt16, _ type: UInt16, _ v: MPValue) {
        let b = MessagePack.encode(v)
        let all = LE.bytes(UInt16(1)) + LE.bytes(type) + LE.bytes(UInt32(b.count)) + b, isCut = cutAnswer == 0
        cutAnswer = cutAnswer.map { $0 - 1 }
        say(port, isCut ? Array(all.dropFirst(496)) : all)
    }

    func next() -> [UInt8]? { !leftovers.isEmpty ? leftovers.removeFirst() : out.isEmpty ? nil : out.removeFirst() }
    func read(within seconds: TimeInterval) throws -> [UInt8]? {
        if written.count >= unplugAfter { throw USBError.unplugged }
        if let p = next() { return p }
        Thread.sleep(forTimeInterval: seconds)
        return nil
    }
    func close() { closed = true }
}

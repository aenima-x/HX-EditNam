import Foundation
import HXCore

public struct PresetEntry: Equatable, Sendable {
    /// 0...127.
    public let index: Int
    public let name: String
    public init(index: Int, name: String) { self.index = index; self.name = name }

    /// As the unit shows it: 1A...32D.
    public var slot: String { Self.slot(index) }
    public static func slot(_ index: Int) -> String { "\(index / 4 + 1)\(["A", "B", "C", "D"][index % 4])" }
}

/// An IR on the unit. Empty slots have no MD5.
public struct IREntry: Equatable, Sendable {
    /// 1...128.
    public let slot: Int
    public let name: String, md5: String
}

/// An open conversation with the unit. Every request is one HX Edit makes itself (docs/hxedit-preset-format.md, "On the
/// wire"). Only `store`, `storeIR`, `rename`, `remove`, `savePlaying` and `set` change what is stored on the unit; `load`, `play` and `make` what it plays.
public final class UnitSession {
    private enum Op: Int {
        case presets = 1, preset = 4, irs = 13, runningPreset = 22, current = 23, setting = 24, setSetting = 25, globals = 85
        case storeIR = 9, renameIR = 10, irSamples = 11, removeIR = 15
        case store = 8, load = 20, play = 21, knob = 30, onOff = 41, savePlaying = 71, snapshot = 88, snapshotName = 89, endStoring = 254, beginStoring = 255
    }
    private enum MessageType { static let request: UInt16 = 2, notification: UInt16 = 4, live: UInt16 = 6 }

    private let requests: Channel, notifications: Channel
    let isCancelled: () -> Bool
    private static let firstID = 1000
    private var nextID = firstID
    /// A preset is being stored: that is never left halfway.
    var isStoring = false

    init(_ link: USBLink, isCancelled: @escaping () -> Bool = { false }) throws {
        requests = Channel(link, hostPort: 0x1001, unitPort: 0x03EF)
        notifications = Channel(link, hostPort: 0x1002, unitPort: 0x03F0)
        self.isCancelled = isCancelled
        Channel.pair(requests, notifications)
        while try link.read(within: 0.1) != nil {}              // anything left of the last session
        do {
            try requests.open()
            try notifications.open()
            try Self.select(4, on: notifications)
            try Self.select(2, on: requests)
        } catch { close(); throw error }
    }

    /// What came isn't an answer to the session's first request: `HXUnit` opens another session and starts over. So that request
    /// has to be one that only reads.
    struct LeftoverAnswer: Error {}
    private static func select(_ service: UInt8, on ch: Channel) throws {
        try ch.send([1, 0, service, 0, 1, 0, 0, 0, service])
        let r = try ch.receive(9, within: 10)
        // what the last session left can come in place of the answer: nothing was asked yet, so open again
        guard r[0] == 0, r[1] == 0 else { throw LeftoverAnswer() }
    }

    func close() {
        notifications.close()
        requests.close()
    }

    /// `orWorking`: "working on it" is answer enough; the unit says it's done on the other connection.
    @discardableResult
    private func ask(_ op: Op, _ args: MPValue, _ type: UInt16 = MessageType.request, orWorking: Bool = false) throws -> MPValue? {
        if !isStoring, isCancelled() { throw USBError.cancelled }
        let id = nextID
        nextID += 1
        let body = MessagePack.encode(.dict([102: .int(id), 100: .int(op.rawValue), 101: args]))
        try requests.send(LE.bytes(UInt16(1)) + LE.bytes(type) + LE.bytes(UInt32(body.count)) + body)
        let deadline = ContinuousClock.now + .seconds(30)
        while .now < deadline {
            let head = try requests.receive(8, within: 30), length = Int(LE.u32(head, 4))
            guard length < 1 << 20 else {
                // seen once on a real unit: the first answer began in the middle of the list of presets
                if id == Self.firstID { throw LeftoverAnswer() }
                throw USBError.unexpected("The unit's answer got mixed up (\(length) bytes). Click Read Unit to try again.")
            }
            var m = try MessagePack.decode(requests.receive(length, within: 30)).value
            // answers are matched by id only: the unit may answer a live request as an ordinary one
            if LE.u16(head, 2) == MessageType.notification { m = m[106] ?? .null }
            guard m[102] == .int(id), let status = m[103]?.int else { continue }
            if status == 1, orWorking { return nil }
            if status == 1 { continue }                         // working on it
            guard status == 0 else { throw USBError.refused("The unit refused a request (\(op), \(status)).") }
            return m[104]
        }
        throw USBError.silent("No answer from the unit")
    }

    /// Names are UTF-8 as written by HX Edit; anything else is taken byte for byte.
    private static func text(_ v: MPValue?) -> String {
        let b = (v?.bytes ?? []).prefix { $0 != 0 }
        return String(validating: b, as: UTF8.self) ?? String(b.map { Character(Unicode.Scalar($0)) })
    }

    public func presetList() throws -> [PresetEntry] {
        guard let list = try ask(.presets, .dict([107: .int(0), 101: .int(2)]))?.array else { throw USBError.unexpected("The unit sent no preset list.") }
        return list.compactMap { e in
            guard case .map(let m) = e, let p = m.first, let i = p.key.int, i >= 0 else { return nil }
            return PresetEntry(index: i, name: Self.text(p.value[109]))
        }
    }

    /// The preset stored in a slot, or nil when the slot is empty.
    public func preset(at index: Int) throws -> [UInt8]? {
        precondition((0..<128).contains(index))
        return try ask(.preset, .dict([107: .int(0), 108: .int(index), 101: .int(2)]))?.bytes
    }

    /// The preset loaded on the unit.
    public func current() throws -> PresetEntry {
        guard let r = try ask(.current, .null, MessageType.live), let i = r[108]?.int else { throw USBError.unexpected("The unit didn't say which preset is loaded.") }
        return PresetEntry(index: i, name: Self.text(r[109]))
    }
    /// The loaded preset as it sounds now, unsaved changes included.
    public func runningPreset() throws -> [UInt8] {
        guard let b = try ask(.runningPreset, .null, MessageType.live)?.bytes else { throw USBError.unexpected("The unit didn't send its running preset.") }
        return b
    }

    /// One of the unit's own settings.
    public func isLine(_ s: GlobalSetting) throws -> Bool {
        guard let v = try ask(.setting, .dict([118: .int(s.rawValue)]), MessageType.live)?[119]?.bool else { throw USBError.unexpected("The unit didn't say its \(s.label).") }
        return v
    }
    /// All of the unit's own settings, as HX Edit reads them for a backup.
    public func globals() throws -> [GlobalValue] {
        guard let b = try ask(.globals, .dict([:]), MessageType.live)?.bytes else { throw USBError.unexpected("The unit sent no settings.") }
        return GlobalValue.all(in: try MessagePack.decode(b).value)
    }

    // MARK: Changing the unit

    /// Changes one of the unit's own settings, and checks it by reading it back.
    public func set(_ s: GlobalSetting, line: Bool) throws {
        _ = try isLine(s)                                       // a session's first request only reads (`LeftoverAnswer`)
        try ask(.setSetting, .dict([118: .int(s.rawValue), 119: .bool(line)]), MessageType.live)
        guard try isLine(s) == line else { throw USBError.refused("The unit didn't change its \(s.label).") }
    }

    /// Waits for the unit to say, on the notification connection, that it's done with request `id`; false if it doesn't.
    @discardableResult
    private func waitUntilDone(_ id: Int, _ seconds: TimeInterval) throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while .now < deadline {
            if notifications.buffer.count < 8 { try notifications.pump(0.02); continue }
            let head = try notifications.receive(8, within: 30), length = Int(LE.u32(head, 4))
            guard length < 1 << 20 else { throw USBError.unexpected("The unit's notification makes no sense (\(length) bytes).") }
            let m = try MessagePack.decode(notifications.receive(length, within: 30)).value
            if LE.u16(head, 2) == MessageType.notification, m[106]?[102] == .int(id) {
                if let status = m[106]?[103]?.int, status != 0 { throw USBError.refused("The unit refused a request (\(status)).") }
                return true
            }
        }
        return false
    }

    /// Stores a preset in a slot, replacing what is there, and reads it back. The unit now and then scrambles the start
    /// of one while writing it; writing it again has fixed that every time. Throws `USBError.damaged` when three writes
    /// didn't: loading such a slot can freeze the unit, so nothing may.
    public func store(_ preset: PresetBlob, name: String, at index: Int) throws {
        precondition((0..<128).contains(index) && (1...16).contains(name.utf8.count))
        if isCancelled() { throw USBError.cancelled }
        isStoring = true
        defer { isStoring = false }
        for attempt in 0..<3 {
            if attempt > 0 { try rest(1) }
            try write(preset.bytes, name, index)
            if try self.preset(at: index) == preset.bytes { return }
        }
        throw USBError.damaged(PresetEntry.slot(index))
    }
    private func write(_ bytes: [UInt8], _ name: String, _ index: Int) throws {
        try ask(.beginStoring, .map([]))
        let id = nextID
        let result = Result {
            try ask(.store, .dict([107: .int(0), 108: .int(index), 109: .cString(name), 123: .bool(false), 124: .bool(false), 125: .int(0), 110: .raw(bytes)]), orWorking: true)
            // the unit stores after answering: ending before it's done scrambles the slot
            try waitUntilDone(id, 5)
        }
        // whatever happened, unless the unit is gone
        let ended = Result { try ask(.endStoring, .map([])) }
        try result.get()
        _ = try ended.get()
        try rest(0.5)
    }
    /// Lets time pass, with the connections kept alive.
    private func rest(_ seconds: TimeInterval) throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while .now < end { try requests.pump(0.02) }
    }

    /// Makes the unit play the preset in a slot.
    public func load(_ index: Int) throws {
        precondition((0..<128).contains(index))
        try ask(.load, .dict([107: .int(0), 108: .int(index)]), MessageType.live, orWorking: true)
        // it says it's done at once, and changes some 0.4 s later
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            try rest(0.1)
            if try current().index == index { return }
        } while .now < deadline
        throw USBError.refused("The unit didn't change to \(PresetEntry.slot(index)).")
    }

    /// Makes the unit play these bytes in place of the preset it has loaded. Nothing is stored: the slot keeps what it holds,
    /// until `savePlaying`. HX Edit does it to undo a change (recorded on 2027-01-01).
    func play(_ preset: PresetBlob) throws {
        let id = nextID
        try ask(.play, .dict([110: .raw(preset.bytes)]), MessageType.live, orWorking: true)
        guard try waitUntilDone(id, 5) else { throw USBError.refused("The unit didn't say that it plays the change.") }
    }
    /// Changes what has a request of its own in the preset the unit is playing.
    public func make(_ c: LiveChange) throws {
        switch c {
        case .knob(let p, let k, let v): try ask(.knob, .dict([98: .int(p), 29: .bool(true), 26: .int(0), 28: .int(k), 119: v]), MessageType.live)
        case .on(let p, let on): try ask(.onOff, .dict([98: .int(p), 59: .bool(on)]), MessageType.live)
        case .snapshot(let k): try ask(.snapshot, .dict([92: .int(k)]), MessageType.live)
        case .snapshotName(let k, let name): try ask(.snapshotName, .dict([92: .int(k), 109: .cString(name)]), MessageType.live)
        }
    }

    /// Stores what the unit is playing in the slot it was loaded from. Read the slot in another session: in one with live
    /// requests the unit has stopped answering others.
    public func savePlaying(as name: String, in index: Int) throws {
        precondition((1...16).contains(name.utf8.count))
        guard try current().index == index else { throw USBError.refused("The unit plays another preset now, so nothing was saved.") }
        isStoring = true
        defer { isStoring = false }
        try ask(.savePlaying, .dict([107: .int(0), 108: .int(index), 109: .cString(name)]), MessageType.live)
        try rest(0.5)
    }

    /// What the unit has announced since the last call: its kind, and what it says.
    func announcements() throws -> [(kind: Int, data: MPValue)] {
        var out: [(Int, MPValue)] = []
        while notifications.buffer.count >= 8, case let n = Int(LE.u32(notifications.buffer, 4)), notifications.buffer.count >= 8 + n {
            let m = try? MessagePack.decode(Array(try notifications.receive(8 + n, within: 1)[8...])).value
            if let k = m?[105]?.int, let d = m?[106]?[106] { out.append((k, d)) }
        }
        return out
    }
    func wait(_ seconds: TimeInterval) throws { try requests.pump(seconds) }

    /// The samples of an IR slot, as they are stored. Not of an empty one: the unit never answers.
    func irSamples(in slot: Int) throws -> [UInt8] {
        guard let b = try ask(.irSamples, .dict([112: .int(slot - 1), 101: .int(2)]))?.bytes else { throw USBError.unexpected("The unit sent no samples for IR slot \(slot).") }
        return b
    }
    /// Stores an IR, and waits until the unit lists it.
    func storeIR(_ samples: [UInt8], _ name: String, _ slot: Int) throws {
        if !isStoring, isCancelled() { throw USBError.cancelled }
        let was = isStoring
        isStoring = true
        defer { isStoring = was }
        let sum = stride(from: 0, to: samples.count, by: 4).reduce(UInt32(0)) { $0 &+ LE.u32(samples, $1) }, md5 = SlotCapture.md5(samples)
        try ask(.storeIR, .dict([112: .int(slot - 1), 113: .int(Int(sum)), 109: .cString(name), 114: .int(1), 115: .int(3),
                                 123: .bool(false), 124: .bool(false), 125: .int(0), 110: .raw(samples)]), orWorking: true)
        try waitForIR(slot, "didn't end up holding “\(name)”. Send it again") { $0?.md5 == md5 }
    }
    func requestRename(_ slot: Int, _ name: String) throws { try ask(.renameIR, .dict([112: .int(slot - 1), 109: .cString(name)]), orWorking: true) }
    func requestRemoval(_ slot: Int) throws { try ask(.removeIR, .dict([112: .int(slot - 1)])) }
    /// The unit's list says when a change is done.
    func waitForIR(_ slot: Int, _ failure: String, until isDone: (IREntry?) -> Bool) throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while .now < deadline {
            if isDone(try irList().first { $0.slot == slot }) { return }
            try rest(0.5)
        }
        throw USBError.refused("IR slot \(slot) \(failure).")
    }

    /// The IR slots.
    public func irList() throws -> [IREntry] {
        (try ask(.irs, .dict([101: .int(2)]))?.array ?? []).compactMap { e in
            e[112]?.int.map { IREntry(slot: $0 + 1, name: Self.text(e[109]), md5: Self.text(e[104])) }
        }
    }
}

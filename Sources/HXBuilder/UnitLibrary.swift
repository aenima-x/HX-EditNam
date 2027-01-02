import Foundation
import HXCore
import HXUSB
import Observation

/// The presets in the sidebar: the unit's, or a backup file's. The whole unit is read at once, which takes seconds, so
/// opening a preset afterwards needs no USB.
@MainActor @Observable final class UnitLibrary {
    struct Stored: Identifiable, Equatable {
        let entry: PresetEntry
        /// Nil for an empty slot.
        let bytes: [UInt8]?
        /// Nothing to lose in it: an empty slot, or a preset with neither a name of its own nor blocks, as `clear` leaves.
        let isBlank: Bool
        var id: Int { entry.index }
        init(entry: PresetEntry, bytes: [UInt8]?) {
            self.entry = entry; self.bytes = bytes
            isBlank = bytes.map { entry.name == Preset(firmware: .stock).name && (try? PresetBlob($0))?.holdsBlocks == false } ?? true
        }
    }
    enum Source: Equatable { case none, unit, file(String) }
    enum State: Equatable { case idle, reading(Double), sending, failed(String) }

    private(set) var presets: [Stored] = []
    private(set) var source = Source.none
    private(set) var state = State.idle
    /// The slot loaded on the unit when it was read.
    private(set) var loaded: Int?
    /// The names of the IRs on the unit, by slot; nil until they're read.
    var irs: [Int: String]? { irEntries.map { Dictionary($0.filter { !$0.md5.isEmpty }.map { ($0.slot, $0.name) }, uniquingKeysWith: { a, _ in a }) } }
    private(set) var irEntries: [IREntry]?
    private(set) var isConnected = false
    /// Which HX Effects it is: its serial number, empty if it has none; nil while there is none.
    private(set) var serial: String?
    /// The name of another Line 6 device that is there instead. Nothing is ever sent to it.
    private(set) var otherModel: String?
    /// Called when a unit is plugged in, or another one in its place, before it is read.
    @ObservationIgnored var arrived: () -> Void = {}
    /// Called when the unit's presets have been read.
    @ObservationIgnored var wasRead: () -> Void = {}
    /// The unit's input and output levels, true for line; nil until they're read.
    private(set) var levels: [GlobalSetting: Bool]?

    @ObservationIgnored private let unit: HXUnit
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?

    /// Has the unit to itself, and makes way for the rest.
    @ObservationIgnored weak var live: LiveEditing?

    init(unit: HXUnit = .shared) { self.unit = unit }
    func liveEditing(_ e: Editor) -> LiveEditing {
        let l = LiveEditing(editor: e, unit: unit) { [weak self] i in self?.source == .unit ? self?.presets.first { $0.id == i }?.bytes : nil }
        l.irMD5s = { [weak self] in Dictionary((self?.irEntries ?? []).filter { !$0.md5.isEmpty }.map { ($0.slot, $0.md5) }, uniquingKeysWith: { a, _ in a }) }
        live = l
        return l
    }

    var isReading: Bool { if case .reading = state { true } else { false } }
    /// The unit is being talked to.
    var isBusy: Bool { isReading || state == .sending }

    private struct Contents: Sendable { var list: [PresetEntry], blobs: [Int: [UInt8]], loaded: Int, irs: [IREntry] }

    func read() async {
        if let task { return await task.value }
        _ = await sending?.result
        state = .reading(0)
        let t = Task {
            let wasLive = await live?.pause() ?? false
            defer { if wasLive { live?.resume() } }
            do {
                found(try unit.check())
                let c = try await unit.session { s in
                    var c = Contents(list: try s.presetList(), blobs: [:], loaded: try s.current().index, irs: try s.irList())
                    for (i, e) in c.list.enumerated() {
                        c.blobs[e.index] = try s.preset(at: e.index)
                        let done = Double(i + 1) / Double(c.list.count)
                        Task { @MainActor in if self.isReading { self.state = .reading(done) } }
                    }
                    return c
                }
                presets = c.list.map { Stored(entry: $0, bytes: c.blobs[$0.index]) }
                irEntries = c.irs
                isConnected = true
                loaded = c.loaded
                source = .unit
                state = .idle
                if !Task.isCancelled { wasRead() }              // cancelled, the app is quitting
            } catch USBError.cancelled { state = .idle } catch { state = .failed(error.localizedDescription) }
        }
        task = t
        await t.value
        task = nil
    }

    /// Ends a reading properly, or waits for a preset on its way to arrive: cut off halfway, the unit's USB can get
    /// stuck, or a slot damaged.
    func stop() async {
        task?.cancel()
        await task?.value
        _ = await sending?.result
        await live?.stop()
    }

    /// Sends a preset to a slot. `keepCopy` gets what it replaces, before anything is written.
    func send(_ s: Sending, keepCopy: @escaping @Sendable ([UInt8]) throws -> Void) async throws -> Sending.Sent {
        guard source == .unit, !isBusy else { throw USBError.refused("Read the unit's presets first.") }
        guard try unit.check() == serial else { throw USBError.refused("Another HX Effects is plugged in now. Read its presets first.") }
        let result = await alone { unit in try await unit.session { try $0.send(s, keepCopy: keepCopy) } }
        if case .failure(USBError.damaged) = result { await read() }
        let sent = try result.get()
        holds(s.slot, s.name, sent.bytes.bytes)
        if sent.loaded { loaded = s.slot }
        return sent
    }
    /// Two presets on their way to each other's slot. Returns why the second isn't there, if it isn't.
    func exchange(_ first: Sending, _ second: Sending, keepCopy: @escaping @Sendable (Int, [UInt8]) throws -> Void) async throws -> (loadProblem: String?, failure: Error?) {
        guard source == .unit, !isBusy else { throw USBError.refused("Read the unit's presets first.") }
        guard try unit.check() == serial else { throw USBError.refused("Another HX Effects is plugged in now. Read its presets first.") }
        let result = await alone { unit in try await unit.session { try $0.exchange(first, second, keepCopy: keepCopy) } }
        if case .failure(USBError.damaged) = result { await read() }
        let (sent, other) = try result.get()
        holds(first.slot, first.name, sent.bytes.bytes)
        if sent.loaded { loaded = first.slot }
        switch other {
        case .success(let o):
            holds(second.slot, second.name, o.bytes.bytes)
            if o.loaded { loaded = second.slot }
            return (sent.loadProblem ?? o.loadProblem, nil)
        case .failure(let e):
            if case USBError.damaged = e { await read() }
            return (sent.loadProblem, e)
        }
    }
    /// Stores what the unit plays in its slot, as it is, and returns what the slot holds then.
    func savePlaying(as name: String, in slot: Int, keepCopy: ([UInt8]) throws -> Void) async throws -> PresetBlob {
        guard source == .unit, !isBusy else { throw USBError.refused("Read the unit's presets first.") }
        if let old = presets.first(where: { $0.id == slot })?.bytes { try keepCopy(old) }
        let result = await alone { unit in
            try await unit.session { try $0.savePlaying(as: name, in: slot) }
            guard let b = try await unit.session({ try $0.preset(at: slot) }), let blob = try? PresetBlob(b) else { throw USBError.damaged(PresetEntry.slot(slot)) }
            return Sending.Sent(bytes: blob, loaded: true, loadProblem: nil)
        }
        let sent = try result.get()
        holds(slot, name, sent.bytes.bytes)
        return sent.bytes
    }
    /// Stores a capture in an IR slot. `keepCopy` gets what it replaces, before anything is written.
    func store(_ c: SlotCapture, in slot: Int, keepCopy: (@Sendable (IREntry, [UInt8]) throws -> Void)?) async throws {
        let expecting = irEntries?.first { $0.slot == slot }?.md5 ?? ""
        try await changeIRs { try $0.store(c, in: slot, expecting: expecting, keepCopy: keepCopy) }
    }
    /// Changes IR slots in one session, and shows what they hold after it, also when it fails.
    func changeIRs(_ work: @escaping @Sendable (UnitSession) throws -> Void) async throws {
        guard isConnected, irEntries != nil, !isBusy else { throw USBError.refused("Read the unit first.") }
        guard try unit.check() == serial else { throw USBError.refused("Another HX Effects is plugged in now. Read its presets first.") }
        let result = await alone { unit in
            try await unit.session { s in
                try work(s)
                return try s.irList()
            }
        }
        if case .failure = result, isConnected, let now = try? await alone({ try await $0.session { try $0.irList() } }).get() { irEntries = now }
        irEntries = try result.get()
    }
    /// The samples of some IR slots.
    func samples(of e: [IREntry]) async throws -> [Int: [UInt8]] {
        guard isConnected, !isBusy else { throw USBError.refused("The unit is busy. Try again in a moment.") }
        return try await alone { try await $0.session { s in try Dictionary(uniqueKeysWithValues: e.map { ($0.slot, try s.samples(of: $0)) }) } }.get()
    }
    /// Reads the levels again: they can be changed on the unit too.
    func readLevels() async throws {
        levels = nil
        guard isConnected, !isBusy else { throw USBError.refused(isConnected ? "The unit is busy. Try again in a moment." : "Plug the unit in by USB and turn it on.") }
        levels = try await alone { try await $0.session(Self.levels) }.get()
    }
    /// Changes one of the levels on the unit. When that fails, shows what the unit says it has.
    func set(_ s: GlobalSetting, line: Bool) async throws {
        guard isConnected, !isBusy else { throw USBError.refused("The unit is busy. Try again in a moment.") }
        let result = await alone { unit in
            try await unit.session { u in
                try u.set(s, line: line)
                return try Self.levels(u)
            }
        }
        if case .failure = result { levels = try? await alone({ try await $0.session(Self.levels) }).get() }
        levels = try result.get()
    }
    private nonisolated static func levels(_ u: UnitSession) throws -> [GlobalSetting: Bool] {
        try Dictionary(uniqueKeysWithValues: GlobalSetting.allCases.map { ($0, try u.isLine($0)) })
    }
    private func holds(_ slot: Int, _ name: String, _ bytes: [UInt8]) {
        if let i = presets.firstIndex(where: { $0.id == slot }) { presets[i] = Stored(entry: PresetEntry(index: slot, name: name), bytes: bytes) }
    }
    func nowPlaying(_ slot: Int) { loaded = slot }
    /// Something of its own that changes what the unit holds, and that quitting waits for.
    private func alone<T: Sendable>(_ work: @escaping @Sendable (HXUnit) async throws -> T) async -> Result<T, Error> {
        state = .sending
        let unit = unit, live = live
        let t = Task {
            let wasLive = await live?.pause() ?? false
            defer { if wasLive { live?.resume() } }
            return try await work(unit)
        }
        sending = Task { _ = await t.result }
        let result = await t.result
        sending = nil
        state = .idle
        return result
    }

    func open(backup data: Data, name: String) throws {
        let b = try Backup.open(data)
        presets = b.presets.map { Stored(entry: PresetEntry(index: $0.index, name: $0.name), bytes: $0.bytes) }
        source = .file(name)
        loaded = nil
        state = .idle
    }
    /// What was read from the unit, as a backup file.
    func backup() throws -> Data {
        try Backup(presets.compactMap { p in p.bytes.map { .init(p.entry, $0) } }).fileData()
    }

    /// Notes what is plugged in; true if it's a unit that wasn't there before.
    @discardableResult func look() -> Bool {
        let result = Result { try unit.check() }, id = try? result.get()
        let other: String? = if case .failure(USBError.otherModel(let n)) = result { n } else { nil }
        if other != otherModel { otherModel = other }
        guard id != serial || (id != nil) != isConnected else { return false }
        isConnected = id != nil
        found(id)
        return id != nil
    }
    private func found(_ id: String?) {
        guard id != serial else { return }
        serial = id
        levels = nil
        if id != nil { arrived() }
    }

    /// Reads the unit when it's plugged in, for as long as the app runs.
    func watch() async {
        while !Task.isCancelled {
            if look(), source == .none || source == .unit { await read() }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

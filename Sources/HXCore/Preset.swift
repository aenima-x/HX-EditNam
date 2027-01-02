import Foundation

/// A preset as the editor holds it. It is a plain value, so undo is keeping the old one, and it encodes as the web
/// page's `state`, so both read each other's files.
public struct Preset: Equatable, Sendable {
    public static let slots = 9, snapshotCount = 4, switchCount = 6
    public static let nameLimit = 16, snapshotNameLimit = 10

    /// What moves a knob: a value in each snapshot, or a pedal, footswitch or MIDI CC between two values.
    public enum Controller: Equatable, Sendable {
        case snapshots([KnobValue])
        case range(ControlSource, min: KnobValue, max: KnobValue, cc: Int?)
    }

    public struct Block: Equatable, Sendable {
        /// The id of an `EffectModel`.
        public var model: String
        public var stereo: Bool
        /// On/off in each snapshot. All the same when `snapshotBypass` is off.
        public var states: [Bool]
        /// Whether snapshots switch the block.
        public var snapshotBypass = true
        /// By knob id. A knob on snapshots holds the current snapshot's value here.
        public var values: [String: KnobValue]
        public var controllers: [String: Controller] = [:]
        public var footswitch: Int?
        public var midiCC: Int?
        public var pedal: PedalBypass?

        public init(_ m: EffectModel, stereo wantStereo: Bool = false) {
            model = m.id
            stereo = !m.hasMono || (m.hasStereo && wantStereo)
            states = Array(repeating: true, count: snapshotCount)
            values = Dictionary(m.knobs.map { [stereo] in ($0.id, $0.defaultValue(stereo: stereo)) }, uniquingKeysWith: { a, _ in a })
        }
        public func value(_ k: Knob) -> KnobValue { values[k.id] ?? k.defaultValue(stereo: stereo) }
    }

    /// A Command Center command: `source` 0-5 Instant, 6-11 Footswitch, 12-13 EXP; seven values for each snapshot.
    public struct Command: Equatable, Sendable, Codable {
        public var source: Int, type: Int, values: [[Int]]
        enum CodingKeys: String, CodingKey { case source = "src", type, values = "vals" }
        public init(source: Int, type: Int, values: [[Int]]) { self.source = source; self.type = type; self.values = values }
    }

    /// A place in the chain. The two paths share the nine slots: each holds one block, on either path.
    public struct Place: Hashable, Sendable {
        public var path: Int, slot: Int
        public init(path: Int, slot: Int) { self.path = path; self.slot = slot }
        /// The unit's number for the place: path A 1...9, path B 12...20.
        public var position: Int { (path == 0 ? 1 : 12) + slot }
        public init?(position: Int) {
            switch position {
            case 1...Preset.slots: self.init(path: 0, slot: position - 1)
            case 12..<12 + Preset.slots: self.init(path: 1, slot: position - 12)
            default: return nil
            }
        }
    }

    public var name = "New Preset"
    public var firmware: Firmware
    public internal(set) var rows: [[Block?]] = Array(repeating: Array(repeating: nil, count: slots), count: 2)
    /// Where path B leaves path A (before this slot, from 1) and rejoins it (after slot `merge` - 1).
    public internal(set) var split = 1, merge = 10
    public var splitValues = Dictionary(uniqueKeysWithValues: Self.splitKnobs.map { ($0.id, $0.default) })
    public var mergeValues = Dictionary(uniqueKeysWithValues: Self.mergeKnobs.map { ($0.id, $0.default) })
    public var outputValues = Dictionary(uniqueKeysWithValues: Self.outputKnobs.map { ($0.id, $0.default) })
    public var snapshotNames = (1...snapshotCount).map { "SNAPSHOT \($0)" }
    public internal(set) var snapshot = 0
    public var commands: [Command] = []
    /// Labels and colours the person gave footswitches 1-6.
    public var switches = Array(repeating: SwitchLook(), count: switchCount)
    /// The slot on the unit it was read from or last sent to.
    public var unitSlot: Int?
    /// The preset as it was read from the unit or last sent to it. It has what the editor doesn't show, tempo included.
    public var base: PresetBlob?

    public init(firmware: Firmware) { self.firmware = firmware }

    public subscript(_ p: Place) -> Block? {
        get { rows[p.path][p.slot] }
        set { rows[p.path][p.slot] = newValue }
    }
    public var places: [Place] { (0..<2).flatMap { p in (0..<Self.slots).map { Place(path: p, slot: $0) } } }
    public var blocks: [Block] { rows.joined().compactMap { $0 } }

    private static func flow(_ id: String, _ type: String, _ lo: Double, _ hi: Double, _ d: Double) -> Knob {
        Knob(id: id, name: id, kind: .decimal, displayType: type, min: .number(lo), max: .number(hi), default: .number(d))
    }
    /// The split's and the merge mixer's knobs, in the unit's order.
    public static let splitKnobs: [Knob] = ["A", "B"].map { s in
        var k = flow("Balance\(s)", "pan", 0, 1, 0.5)
        k.name = "Balance \(s)"
        return k
    }
    public static let mergeKnobs: [Knob] = [
        flow("A Level", "db", -60, 12, 0), flow("A Pan", "pan", 0, 1, 0.5), flow("B Level", "db", -60, 12, 0), flow("B Pan", "pan", 0, 1, 0.5),
        Knob(id: "B Polarity", name: "B Polarity", kind: .toggle, min: .bool(false), max: .bool(true), default: .bool(false),
             labels: [0: "Normal", 1: "Inverted"]),
        flow("Level", "db", -60, 12, 0)]
    /// The output's. The HX Effects' input has none.
    public static let outputKnobs: [Knob] = [("pan", "Pan", "pan", 0.0, 1.0, 0.5), ("gain", "Level", "db", -120, 20, 0)].map { id, name, type, lo, hi, d in
        var k = flow(id, type, lo, hi, d)
        k.name = name
        return k
    }
}

// MARK: - Files

extension Preset.Controller: Codable {
    private enum Keys: String, CodingKey { case src, vals, min, max, cc }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self), src = try c.decode(ControlSource.self, forKey: .src)
        self = if src == .snapshots { .snapshots(try c.decode([KnobValue].self, forKey: .vals)) }
            else { .range(src, min: try c.decode(KnobValue.self, forKey: .min), max: try c.decode(KnobValue.self, forKey: .max),
                          cc: try c.decodeIfPresent(Int.self, forKey: .cc)) }
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Keys.self)
        switch self {
        case .snapshots(let v):
            try c.encode(ControlSource.snapshots, forKey: .src); try c.encode(v, forKey: .vals)
        case let .range(src, lo, hi, cc):
            try c.encode(src, forKey: .src); try c.encode(lo, forKey: .min); try c.encode(hi, forKey: .max); try c.encodeIfPresent(cc, forKey: .cc)
        }
    }
}

extension Preset {
    static let fileFormat = "hx-effects-preset-builder"

    /// The page's names for what it saves.
    private struct SavedBlock: Codable {
        var model: String, enabled: Bool?, stereo: Bool?
        var values: [String: KnobValue]?
        var snap: [Bool]?, snapBypass: Bool?
        var ctl: [String: Controller]?
        var fs: Int?, midiCC: Int?
        var pedal: PedalBypass?                 // this and the state's last two are the app's own: the page leaves them be
    }
    private struct SavedFlow: Codable { var model: String, stereo = false, values: [String: KnobValue] }
    private struct SavedState: Codable {
        struct Snaps: Codable { var names: [String], cur: Int }
        var name: String?, device: String?, build: String?
        var rows: [[SavedBlock?]]
        var split: Int?, merge: Int?, snaps: Snaps?
        var splitBlock: SavedFlow?, mergeBlock: SavedFlow?
        var cmds: [Command]?, unitSlot: Int?
        var switches: [SwitchLook]?, base: Data?
        var output: [String: KnobValue]?
    }
    private struct SavedFile: Codable { var format: String, version: Int, state: SavedState }

    public struct Opened: Sendable {
        public var preset: Preset
        /// Models the file's firmware build doesn't have.
        public var unknownBlocks = 0
        /// Blocks moved along so that each place holds one.
        public var movedBlocks = 0
        /// Blocks at places the editor doesn't know.
        public var skippedBlocks = 0
        /// What a stored preset has that the editor doesn't hold, and that building it again leaves out.
        public var notKept: [String] = []
    }

    /// The preset as a file the web page also opens.
    public func fileData() throws -> Data {
        let rows = rows.map { $0.map { b in b.map {
            SavedBlock(model: $0.model, enabled: $0.states[snapshot], stereo: $0.stereo, values: $0.values, snap: $0.states,
                       snapBypass: $0.snapshotBypass ? nil : false, ctl: $0.controllers.isEmpty ? nil : $0.controllers,
                       fs: $0.footswitch, midiCC: $0.midiCC, pedal: $0.pedal)
        } } }
        let state = SavedState(name: name, device: "hfx", build: firmware.rawValue, rows: rows, split: split, merge: merge,
                               snaps: .init(names: snapshotNames, cur: snapshot), splitBlock: SavedFlow(model: "@split", values: splitValues),
                               mergeBlock: SavedFlow(model: "@merge", values: mergeValues), cmds: commands, unitSlot: unitSlot,
                               switches: switches.allSatisfy { $0 == SwitchLook() } ? nil : switches, base: base.map { Data($0.bytes) },
                               output: outputValues)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(SavedFile(format: Self.fileFormat, version: 1, state: state))
    }

    /// Opens a file saved by the app or the web page. `library` gives the models of the firmware the file is for.
    public static func open(_ data: Data, library: (Firmware) -> ModelLibrary) throws -> Opened {
        struct Head: Decodable { var format: String? }
        guard let head = try? JSONDecoder().decode(Head.self, from: data), head.format == fileFormat else {
            throw PresetError("That isn't a preset file saved by this app or the web preset builder.")
        }
        let s: SavedState
        do { s = try JSONDecoder().decode(SavedFile.self, from: data).state }
        catch { throw PresetError("That file's preset can't be read.") }
        guard (1...2).contains(s.rows.count), s.device == nil || s.device == "hfx" else { throw PresetError("That file's preset can't be read.") }

        let fw = s.build.flatMap(Firmware.init) ?? .full, lib = library(fw)
        var out = Opened(preset: Preset(firmware: fw))
        out.preset.name = s.name ?? out.preset.name
        if let snaps = s.snaps {
            for (k, n) in snaps.names.prefix(snapshotCount).enumerated() { out.preset.snapshotNames[k] = n }
            out.preset.snapshot = min(max(0, snaps.cur), snapshotCount - 1)
        }
        for (p, row) in s.rows.enumerated() {
            for (i, saved) in row.prefix(slots).enumerated() {
                guard let saved else { continue }
                if let b = adopt(saved, lib, snapshot: out.preset.snapshot) { out.preset.rows[p][i] = b } else { out.unknownBlocks += 1 }
            }
        }
        out.preset.split = min(max(1, s.split ?? 1), slots)
        out.preset.merge = min(max(out.preset.split + 1, s.merge ?? 10), slots + 1)
        out.preset.splitValues.merge(s.splitBlock?.values ?? [:]) { _, b in b }
        out.preset.mergeValues.merge(s.mergeBlock?.values ?? [:]) { _, b in b }
        out.preset.commands = (s.cmds ?? []).filter { c in
            (0..<PresetBuilder.commandSources).contains(c.source) && c.values.count == snapshotCount
                && c.values.allSatisfy { $0.count == PresetBuilder.commandValues }
        }
        out.preset.unitSlot = s.unitSlot
        if let l = s.switches, l.count == switchCount { out.preset.switches = l }
        out.preset.base = s.base.flatMap { try? PresetBlob([UInt8]($0)) }
        // up to 1.0.9 a file said nothing of the output, and the preset it was read from kept its own
        out.preset.outputValues.merge(s.output ?? out.preset.base.flatMap { try? storedOutput($0.body()) } ?? [:]) { _, b in b }
        out.movedBlocks = out.preset.stagger()
        return out
    }

    /// Ids older pages gave the custom effects, before the page read the firmware's tables.
    private static let oldIDs = [
        "HD2_AmpNAMLite": "HD2_DistRegalBassDIMono", "HD2_ClickMetronome": "HD2_DelayModChorusEchoMono",
        "HD2_DistGeiger": "HD2_DistMegaphoneMono", "HD2_DistCommander": "HD2_DistXenomorphFuzzMono", "HD2_DistCorrupt": "HD2_DM4OctaveFuzz",
        "HD2_DistOttobit": "HD2_DistBitcrusherMono", "HD2_DistDoomChug": "HD2_DistPocketFuzzMono", "HD2_DistPureWhitey": "HD2_DistTycoctaviaFuzzMono",
        "HD2_PitchGreasyStrangler": "VIC_PitchBoctaverMono", "HD2_DelayDrumChapel": "VIC_DelayRatchetMono",
        "HD2_PitchBethblahem": "HD2_PitchTwinHarmonyMono", "HD2_DelayPuggyPuncher": "HD2_DelaySweepEchoMono"]

    private static func adopt(_ s: SavedBlock, _ lib: ModelLibrary, snapshot: Int) -> Block? {
        guard let m = lib[s.model] ?? oldIDs[s.model].flatMap(lib.model(firmwareName:)) ?? lib.model(firmwareName: s.model) else { return nil }
        // knob names have been spelled several ways (Gate_Range / Gate Range), and custom effects' were slotN
        func plain(_ x: String) -> String { x.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }
        func knob(_ key: String) -> Knob? {
            if let k = m.knob(key) { return k }
            if key.hasPrefix("slot"), let n = Int(key.dropFirst(4)), let k = m.knobs.first(where: { $0.slot == n }) { return k }
            return m.knobs.first { plain($0.id) == plain(key) }
        }
        var b = Block(m)
        for (k, v) in s.values ?? [:] { if let id = knob(k)?.id { b.values[id] = v } }
        b.stereo = (s.stereo ?? b.stereo) ? m.hasStereo : !m.hasMono
        b.snapshotBypass = s.snapBypass ?? true
        let on = s.enabled ?? true
        b.states = s.snap.flatMap { $0.count == snapshotCount ? $0 : nil } ?? Array(repeating: on, count: snapshotCount)
        if !b.snapshotBypass { b.states = Array(repeating: on, count: snapshotCount) }
        for (k, c) in s.ctl ?? [:] {
            if case .snapshots(let v) = c, v.count != snapshotCount { continue }
            if let id = knob(k)?.id { b.controllers[id] = c }
        }
        b.footswitch = s.fs.flatMap { (1...6).contains($0) ? $0 : nil }
        b.midiCC = s.midiCC.flatMap { (0...127).contains($0) ? $0 : nil }
        b.pedal = s.pedal.flatMap { $0.source == .exp1 || $0.source == .exp2 ? $0 : nil }
        if m.blockType == FirmwareModel.loopType { b.values[Knob.trailsID] = s.values?[Knob.trailsID] }
        return b
    }
}

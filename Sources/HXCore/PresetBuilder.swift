import Foundation

/// What a preset holds, in the firmware's terms: the input of `PresetBuilder` (preset-core.js's spec).
public struct PresetSpec: Sendable {
    public struct Block: Sendable {
        /// Path A 1...9, path B 12...20.
        public var pos: Int
        /// The firmware's model name.
        public var model: String
        /// Knob values in the model's parameter order (then Trails or Mic, for the block types that store one).
        public var values: [KnobValue]
        public var on = true
        public var footswitch: Int?
        public var label: String?
        public var midiBypass: Int?
        /// False: the block is the same in every snapshot.
        public var snapshotBypass = true
        /// On/off in each snapshot; nil leaves `on` in all of them.
        public var states: [Bool]?
        public var pedal: PedalBypass?
    }
    public struct SnapshotKnob: Sendable { public var pos: Int, knob: Int, values: [KnobValue] }
    public struct Control: Sendable {
        public var pos: Int, knob: Int, source: ControlSource
        public var min: KnobValue?, max: KnobValue?
        public var cc: Int?, label: String?
    }
    public struct Command: Sendable {
        /// Instant 1-6 (0...5), Footswitch 1-6 (6...11), EXP 1-2 (12, 13).
        public var source: Int
        public var type: Int
        /// Seven values for each snapshot.
        public var values: [[Int]]
    }

    public var name = "New Preset"
    public var split = 1, merge = 10
    public var splitValues: [KnobValue] = [], mergeValues: [KnobValue] = [], outputValues: [KnobValue] = []
    public var blocks: [Block] = []
    /// The snapshot the preset opens on, from 0.
    public var snapshot = 0
    public var snapshotNames: [String] = []
    public var snapshotKnobs: [SnapshotKnob] = []
    public var controls: [Control] = []
    public var commands: [Command] = []
    /// Footswitches 1-6.
    public var switches: [SwitchLook] = []
}

/// An expression pedal turning a block on and off. The numbers' meanings are those of HX Edit's files; the defaults are what all
/// 16 such presets read from a unit have (Line 6's own, all on EXP 1).
public struct PedalBypass: Equatable, Sendable, Codable {
    public var source: ControlSource
    var behavior = 0, position = 5, wait = 300
    /// The pedal is past `position`, so the block is the opposite of what it is at the heel.
    var isPast = false
    /// The unit's "Toggle". Its other two behaviours haven't been seen in a preset.
    var changesToOpposite: Bool { behavior == 0 }

    public init(_ source: ControlSource) { self.source = source }
    init(_ source: ControlSource, behavior: Int, position: Int, wait: Int, isPast: Bool) {
        self.source = source; self.behavior = behavior; self.position = position; self.wait = wait; self.isPast = isPast
    }

    init?(_ source: ControlSource, stored c: MPValue) {
        guard source == .exp1 || source == .exp2, let v = c[1]?.int, let p = c[9]?.int, let w = c[10]?.int, let i = c[11]?.bool else { return nil }
        self.source = source; behavior = v; position = p; wait = w; isPast = i
    }
    /// The names in files saved before the last one's meaning was known.
    private enum CodingKeys: String, CodingKey { case source, behavior = "value", position, wait, isPast = "inverted" }
}

/// What a person can set on a footswitch, whatever it does.
public struct SwitchLook: Equatable, Sendable, Codable {
    public static let labelLimit = 16
    /// Nil: the unit's own label.
    public var label: String?
    /// The unit's number for a colour of its own.
    public var colour: Int?
    public var momentary = false
    public init(label: String? = nil, colour: Int? = nil, momentary: Bool = false) {
        self.label = label; self.colour = colour; self.momentary = momentary
    }
    init(stored e: MPValue) {
        self.init(label: e[13] == .bool(true) ? e[14]?.text : nil, colour: e[15] == .bool(true) ? e[16]?.int : nil, momentary: e[12] == .bool(true))
    }
}

/// What moves a knob. The raw value is the name saved in preset files.
public enum ControlSource: String, Codable, CaseIterable, Sendable {
    case snapshots, exp1, exp2, fs1, fs2, fs3, fs4, fs5, fs6, midi

    /// The source's list in the preset's section 4.
    var number: Int {
        switch self {
        case .exp1: 1
        case .exp2: 2
        case .fs1, .fs2, .fs3, .fs4, .fs5, .fs6: footswitch! + 2
        case .midi: 9
        case .snapshots: 10
        }
    }
    init?(number: Int) {
        guard let s = Self.allCases.first(where: { $0.number == number }) else { return nil }
        self = s
    }
    public var label: String {
        switch self {
        case .snapshots: "Snapshots"
        case .exp1: "EXP 1"
        case .exp2: "EXP 2"
        case .midi: "MIDI CC"
        default: "FS\(footswitch!)"
        }
    }
    /// 1...6 for a footswitch.
    public var footswitch: Int? {
        switch self {
        case .fs1: 1
        case .fs2: 2
        case .fs3: 3
        case .fs4: 4
        case .fs5: 5
        case .fs6: 6
        default: nil
        }
    }
}

/// Builds the preset the unit stores: the same rules and the same bytes as tools/preset-builder/preset-core.js, which
/// was checked against presets saved by HX Edit and by the unit. Several of these rules are there because breaking them
/// froze a unit: see docs/hxedit-preset-format.md before changing anything here.
public struct PresetBuilder {
    static let pathA = 1...9, pathB = 12...20
    static let outputPos = 10, splitPos = 11, mergePos = 21
    static let shortLoopers: Set = ["HD2_LooperMono", "HD2_LooperStereo", "HD2_LooperOneSwitchMono", "HD2_LooperOneSwitchStereo"]
    static let commandSources = 14, commandValues = 7

    let table: FirmwareTable
    /// The MD5 of the samples in each User IR slot: an IR block stores its slot's.
    let irMD5s: [Int: String]
    let keeping: Keeping?
    private var blob: PresetBlob

    /// The preset being built is `base` with changes made to it: what they don't touch stays as the unit had it.
    struct Keeping { var commands: Bool }

    /// `base` is a preset read from the unit: its tempo, settings and the rest are kept; its blocks, footswitches,
    /// controllers, commands and snapshot values are replaced.
    static func build(base: PresetBlob, spec: PresetSpec, table: FirmwareTable, irMD5s: [Int: String] = [:], keeping: Keeping? = nil) throws -> PresetBlob {
        var b = PresetBuilder(table: table, irMD5s: irMD5s, keeping: keeping, blob: base)
        try b.build(spec)
        return b.blob
    }

    private mutating func build(_ spec: PresetSpec) throws {
        let body = try blob.body()
        guard let places = body[0]?[22]?.array, places.count > Self.mergePos, let switches = body[3]?[8]?.array else {
            throw PresetError("the base preset has no block list")
        }
        for (pos, blk) in places.enumerated() where Self.holdsBlock(blk) { try removeBlock(pos) }
        for j in switches.indices { try blob.replace([3, 8, j], with: .null) }
        for b in spec.blocks { try addBlock(b) }
        try applyControls(spec)
        if keeping?.commands == true { try showCommands(of: spec.snapshot, was: body) } else { try applyCommands(spec) }
        if keeping != nil { try keepSwitches(of: body) }
        // always written: a base with 0 and 0 left the unit's block diagram empty and crashed it
        try blob.set([0, 22, Self.splitPos, 20, 15, 13], to: spec.split)
        try blob.set([0, 22, Self.mergePos, 20, 17, 13], to: spec.merge)
        for (i, v) in spec.splitValues.enumerated() { try blob.set([0, 22, Self.splitPos, 20, 15, 7, 4, i], to: Self.plain(v)) }
        for (i, v) in spec.outputValues.enumerated() { try blob.set([0, 22, Self.outputPos, 20, 7, 4, i], to: Self.plain(v)) }
        for (i, v) in spec.mergeValues.enumerated() { try blob.set([0, 22, Self.mergePos, 20, 17, 7, 4, i], to: Self.plain(v)) }
    }

    // MARK: Blocks

    static func holdsBlock(_ blk: MPValue) -> Bool { blk[19] == .int(6) || blk[19] == .int(7) }
    private static func plain(_ v: KnobValue) -> MPValue {
        switch v { case .bool(let b): .bool(b); case .number(let x): .float(x) }
    }
    /// A knob's value in the type the firmware gives the parameter.
    static func typed(_ kind: FirmwareModel.Param.Kind, _ v: KnobValue) -> MPValue {
        let x = v.double.isNaN ? 0 : v.double
        return switch kind {
        case .bool: .bool(v.isOn)
        case .int: .int(Int(x.rounded(.toNearestOrEven)))
        case .float: .float(x)
        }
    }

    static func makeBlock(_ m: FirmwareModel, name: String, values: [KnobValue], on: Bool, irMD5: String?) throws -> MPValue {
        var vals = m.params.enumerated().map { i, p in typed(p.type, i < values.count ? values[i] : p.default) }
        let extra = values.count > m.params.count ? values[m.params.count] : nil
        if shortLoopers.contains(name) {
            return .dict([19: .int(7), 20: .dict([8: .int(m.pid), 9: .int(m.btype), 10: .bool(on),
                                                 7: .dict([2: .int(4), 3: .int(4), 4: .array(Array(vals.prefix(4)))])])])
        }
        var counted = vals.count                       // the Trails switch and a cab's Mic aren't counted
        if FirmwareModel.trailsTypes.contains(m.btype) {
            if m.hasOwnTrails { counted -= 1 } else { vals.append(.bool(extra?.isOn ?? false)) }
        } else if m.btype == FirmwareModel.loopType, let extra {
            vals.append(.bool(extra.isOn))              // the unit stores it or not
        }
        if m.btype == FirmwareModel.cabType {
            vals.append(.int(max(0, min(15, typed(.int, extra ?? .number(0)).int!))))
        }
        var d: [MPPair] = [
            MPPair(key: .int(24), value: .dict([23: .bool(false), 25: .int(m.pid), 26: .int(-1)])),
            MPPair(key: .int(9), value: .int(m.btype)),
            MPPair(key: .int(10), value: .bool(on)),
            MPPair(key: .int(11), value: .dict([2: .int(vals.count), 3: .int(counted), 4: .array(vals)])),
        ]
        if m.btype == FirmwareModel.irType {
            guard let irMD5 else { throw PresetError("an IR block needs the MD5 of the IR in its slot") }
            d.append(MPPair(key: .int(27), value: .raw(Array(irMD5.utf8))))
        } else {
            d.append(MPPair(key: .int(12), value: .dict([2: .int(0), 3: .int(0), 4: .array([])])))
        }
        return .dict([19: .int(6), 20: .map(d)])
    }

    private mutating func setSnapshotStates(_ pos: Int, _ on: Bool) throws {
        for (k, snap) in (try blob.body()[10]?[10]?.array ?? []).enumerated() {
            if let st = snap[3]?[pos]?.array, st.count > 1, st[1] != .null { try blob.set([10, 10, k, 3, pos, 1], to: on) }
        }
    }
    private mutating func setPathB(_ used: Bool) throws {
        try blob.set([0, 22, Self.splitPos, 20, 18], to: used)
        try blob.set([0, 22, Self.mergePos, 20, 18], to: used)
        try blob.set([0, 21], to: used ? 1 : 0)
    }
    private mutating func removeBlock(_ pos: Int) throws {
        try blob.replace([0, 22, pos], with: .dict([19: .int(8), 20: .null]))
        try setSnapshotStates(pos, true)
        guard Self.pathB.contains(pos), let places = try blob.body()[0]?[22]?.array else { return }
        if !Self.pathB.contains(where: { Self.holdsBlock(places[$0]) }) { try setPathB(false) }
    }
    private mutating func addBlock(_ b: PresetSpec.Block) throws {
        guard let m = table[b.model] else { throw PresetError("model \(b.model) is not in this firmware") }
        var md5: String?
        if m.btype == FirmwareModel.irType {
            let slot = Self.typed(.int, b.values.first ?? m.params[0].default).int!
            md5 = irMD5s[slot]
            if md5 == nil { throw PresetError("IR block at \(b.pos): User IR slot \(slot) is empty on the unit") }
        }
        guard Self.pathA.contains(b.pos) || Self.pathB.contains(b.pos) else { throw PresetError("block position \(b.pos): 1..9 or 12..20") }
        guard try blob.body()[0]?[22]?[b.pos]?[19] == .int(8) else { throw PresetError("block position \(b.pos) is not empty") }
        try blob.replace([0, 22, b.pos], with: Self.makeBlock(m, name: b.model, values: b.values, on: b.on, irMD5: md5))
        if Self.pathB.contains(b.pos) { try setPathB(true) }
        try setSnapshotStates(b.pos, b.on)
    }

    // MARK: Footswitches

    /// The lit and dim LED colours of a footswitch, by its block's category.
    static func led(_ category: String, on: Bool) -> Int {
        let c: (Int, Int) = switch category {
        case "amp", "preamp": (0xff0003, 0x0d0001)
        case "dynamics", "eq": (0x84ff00, 0x080c00)
        case "modulation": (0x0032ff, 0x00040d)
        case "delay": (0x06ff00, 0x010900)
        case "reverb": (0xff2d00, 0x100400)
        case "pitch", "synth", "filter", "wah": (0x3200ff, 0x03000b)
        case "ir": (0xff0028, 0x0b0007)
        case "cab": (0xff0003, 0x0b0000)
        case "looper", "send", "return", "fxloop", "volume": (0x6bffce, 0x07100c)
        default: (0xd0af00, 0x080600)
        }
        return on ? c.0 : c.1
    }
    static let plainColour = 462860

    private enum SwitchEntry {
        case bypass(pos: Int, label: String, on: Bool, category: String)
        case knob(pos: Int, knob: Int, label: String)
        case command(label: String)

        func encoded(order: Int, _ look: SwitchLook) -> MPValue {
            let what: MPValue = switch self {
            case let .bypass(pos, label, on, category):
                .dict([0: .int(1), 5: .cString(label), 6: .int(led(category, on: on)), 7: .bool(on), 8: .int(pos)])
            case let .knob(pos, knob, label):
                .dict([0: .int(2), 5: .cString(label), 6: .int(plainColour), 7: .bool(false), 8: .int(pos), 2: .int(0),
                       9: .dict([28: .int(0), 29: .int(knob), 41: .bool(false)])])
            case let .command(label):
                .dict([0: .int(3), 5: .cString(label), 6: .int(plainColour), 7: .bool(false)])
            }
            return .dict([10: .int(order), 11: what, 12: .bool(look.momentary), 14: .cString(look.label ?? ""), 13: .bool(look.label != nil),
                          16: .int(look.colour ?? 0), 15: .bool(look.colour != nil)])
        }
    }

    /// Field 10, in assignment order: the first entry 7 if it turns a block on/off, 0 if it moves a knob; later ones
    /// count down from 7 (after a knob) or 6 (after an on/off); a command's is 6. Two entries with the same number
    /// froze the unit.
    private static func encodeSwitch(_ entries: [SwitchEntry], _ look: SwitchLook) -> MPValue {
        var c = 7, out: [MPValue] = []
        for (k, e) in entries.enumerated() {
            let order: Int
            switch e {
            case .command: order = 6
            case .knob where k == 0: order = 0
            default: order = c; c -= 1
            }
            out.append(e.encoded(order: order, look))
        }
        return .array(out.reversed())
    }

    /// A switch that still does what it did keeps its entries, with their order, labels and colours; only what is on now
    /// is brought up to date. One that changed keeps the labels of what it still moves.
    private mutating func keepSwitches(of old: MPValue) throws {
        let new = try blob.body()
        struct Use: Hashable { var kind: Int?, model: Int?, knob: Int?, pos: Int? }
        func use(_ e: MPValue, _ body: MPValue, place: Bool = true) -> Use {
            let w = e[11], pos = w?[8]?.int, d = pos.flatMap { body[0]?[22]?[$0]?[20] }
            return Use(kind: w?[0]?.int, model: d?[24]?[25]?.int ?? d?[8]?.int, knob: w?[9]?[29]?.int, pos: place ? pos : nil)
        }
        let oldLists = old[3]?[8]?.array ?? []
        let labels = Dictionary(oldLists.flatMap { $0.array ?? [] }.compactMap { e in e[11]?[5].map { (use(e, old, place: false), $0) } }, uniquingKeysWith: { a, _ in a })
        for (j, list) in (new[3]?[8]?.array ?? []).enumerated() {
            guard let made = list.array, !made.isEmpty else { continue }
            let was = j < oldLists.count ? oldLists[j].array ?? [] : []
            let byUse = Dictionary(made.map { (use($0, new), $0) }, uniquingKeysWith: { a, _ in a })
            let out: [MPValue]
            if was.count == made.count, byUse.count == made.count, Set(was.map { use($0, old) }) == Set(byUse.keys) {
                out = was.map { e in
                    let now = byUse[use(e, old)]!
                    var e = e, w = e[11]!
                    if w[0] == .int(1), w[7] != now[11]?[7] { w = w.with(7, now[11]![7]!).with(6, now[11]![6]!) }
                    e = e.with(11, w)
                    for k in 12...16 { if let v = now[k], v != e[k] { e = e.with(k, v) } }
                    return e
                }
            } else {
                out = made.map { e in labels[use(e, new, place: false)].map { e.with(11, e[11]!.with(5, $0)) } ?? e }
            }
            if out != made { try blob.replace([3, 8, j], with: .array(out)) }
        }
    }

    // MARK: Snapshots and controllers

    private struct ControlledKnob {
        var source: ControlSource, pos: Int, knob: Int, param: FirmwareModel.Param
        var lo: MPValue, hi: MPValue, cc: Int, values: [KnobValue]?, label: String?
    }

    private static func fullRange(_ p: FirmwareModel.Param) -> (MPValue, MPValue) {
        switch p.type {
        case .bool: (.bool(false), .bool(true))
        case .int: (typed(.int, p.min), typed(.int, p.max))
        case .float: (.float(p.min.double), .float(p.max.double))
        }
    }

    private mutating func applyControls(_ spec: PresetSpec) throws {
        let body = try blob.body()
        guard let snaps = body[10]?[10]?.array, let slots = snaps.first?[2]?.array?.count,
              let lists = body[4]?.array, let nswitches = body[3]?[8]?.array?.count else {
            throw PresetError("the base preset has no snapshots")
        }
        let n = snaps.count, bypass = body[10]?[13]?.array, cur = spec.snapshot
        guard (0..<n).contains(cur) else { throw PresetError("the snapshot to open on: 1..\(n)") }
        try blob.replace([4], with: .array(Array(repeating: .null, count: lists.count)))
        let unused = MPValue.array([.bool(false), .int(64), .null])
        for k in 0..<n {
            try blob.replace([10, 10, k, 2], with: .array(Array(repeating: unused, count: snaps[k][2]?.array?.count ?? slots)))
        }
        for pos in (bypass ?? []).indices { try blob.set([10, 13, pos], to: true) }
        for (k, name) in spec.snapshotNames.prefix(n).enumerated() { try blob.replace([10, 10, k, 4], with: .cString(name)) }

        for b in spec.blocks {
            guard let states = b.states else { continue }
            // different states with snapshot bypass off froze the unit
            guard b.snapshotBypass else { throw PresetError("block \(b.pos): snapshots don't switch it, so it can't have a state in each") }
            guard states.count == n else { throw PresetError("block \(b.pos): \(n) on/off values, one per snapshot") }
            for k in 0..<n { try blob.set([10, 10, k, 3, b.pos, 1], to: states[k]) }
            try blob.set([0, 22, b.pos, 20, 10], to: states[cur])
        }

        let blocks = Dictionary(spec.blocks.map { ($0.pos, $0) }, uniquingKeysWith: { _, b in b })
        func param(_ pos: Int, _ knob: Int) throws -> FirmwareModel.Param {
            guard let b = blocks[pos] else { throw PresetError("a controller: no block at \(pos)") }
            guard !Self.shortLoopers.contains(b.model) else { throw PresetError("the looper's knobs can't take a controller") }
            guard let p = table[b.model]?.params, p.indices.contains(knob) else { throw PresetError("\(b.model) has no knob \(knob)") }
            return p[knob]
        }

        var entries: [ControlSource: [MPValue]] = [:], switches: [Int: [SwitchEntry]] = [:], nextID = 0
        for b in spec.blocks {
            if let cc = b.midiBypass {
                entries[.midi, default: []].append(.dict([0: .int(nextID), 1: .dict([
                    0: .int(ControlSource.midi.number), 1: .int(cc), 2: .null, 3: .null, 4: .int(2), 5: .int(b.pos),
                    9: .int(5), 10: .int(300), 11: .bool(true), 12: .int(0)])]))
                nextID += 1
            }
            if let p = b.pedal {
                guard p.source == .exp1 || p.source == .exp2 else { throw PresetError("block \(b.pos): only EXP 1 or 2 can turn it on and off") }
                entries[p.source, default: []].append(.dict([0: .int(nextID), 1: .dict([
                    0: .int(p.source.number), 1: .int(p.behavior), 2: .null, 3: .null, 4: .int(2), 5: .int(b.pos),
                    9: .int(p.position), 10: .int(p.wait), 11: .bool(p.isPast)])]))
                nextID += 1
            }
            if !b.snapshotBypass, bypass != nil { try blob.set([10, 13, b.pos], to: false) }
            if let f = b.footswitch {
                guard (1...nswitches).contains(f), let m = table[b.model] else { throw PresetError("footswitch \(f): 1..\(nswitches)") }
                // a looper's switch is stored off and dim whatever the block's state
                let on = Self.shortLoopers.contains(b.model) ? false : b.states?[cur] ?? b.on
                switches[f, default: []].append(.bypass(pos: b.pos, label: b.label ?? m.display, on: on, category: m.category))
            }
        }

        var knobs: [ControlledKnob] = []
        for k in spec.snapshotKnobs {
            let p = try param(k.pos, k.knob), r = Self.fullRange(p)
            guard k.values.count == n else { throw PresetError("\(p.name): \(n) values, one per snapshot") }
            knobs.append(ControlledKnob(source: .snapshots, pos: k.pos, knob: k.knob, param: p, lo: r.0, hi: r.1, cc: 4, values: k.values, label: nil))
        }
        for c in spec.controls {
            guard c.source != .snapshots else { throw PresetError("a knob on snapshots needs its values") }
            let p = try param(c.pos, c.knob), r = Self.fullRange(p)
            if c.source == .midi, c.cc == nil { throw PresetError("\(p.name): a MIDI control needs a CC number") }
            knobs.append(ControlledKnob(source: c.source, pos: c.pos, knob: c.knob, param: p,
                                        lo: c.min.map { Self.typed(p.type, $0) } ?? r.0, hi: c.max.map { Self.typed(p.type, $0) } ?? r.1,
                                        cc: c.source == .midi ? c.cc! : 4, values: nil, label: c.label))
        }
        guard knobs.count <= slots else { throw PresetError("at most \(slots) controlled knobs in a preset") }
        for (slot, k) in knobs.enumerated() {
            let id = nextID, at = [0, 22, k.pos, 20, 11, 4, k.knob]
            nextID += 1
            let vals: [MPValue]
            if let v = k.values {
                vals = v.map { Self.typed(k.param.type, $0) }
                try blob.set(at, to: vals[cur])
            } else {
                guard let v = try blob.body()[0]?[22]?[k.pos]?[20]?[11]?[4]?[k.knob] else { throw PresetError("\(k.param.name): no value") }
                vals = Array(repeating: v, count: n)
            }
            for s in 0..<n { try blob.replace([10, 10, s, 2, slot], with: .array([.bool(false), .int(id), vals[s]])) }
            entries[k.source, default: []].append(.dict([0: .int(id), 1: .dict([
                0: .int(k.source.number), 1: .int(k.cc), 2: k.lo, 3: k.hi, 4: .int(0), 5: .int(k.pos),
                6: .dict([28: .int(0), 29: .int(k.knob), 41: .bool(false)]), 7: .int(0), 13: .bool(false)])]))
            if let f = k.source.footswitch { switches[f, default: []].append(.knob(pos: k.pos, knob: k.knob, label: k.label ?? k.param.name)) }
        }
        for (source, list) in entries { try blob.replace([4, source.number], with: .array(list.reversed())) }

        for c in spec.commands where (6...11).contains(c.source) {
            let f = c.source - 5
            guard switches[f] == nil else {
                throw PresetError("Footswitch \(f) has a block or knob and a Command Center command: a command needs a switch of its own")
            }
            switches[f] = [.command(label: Self.commandLabels[c.type] ?? "Command")]
        }
        if let (f, list) = switches.first(where: { $0.value.count > Preset.switchLimit }) { throw PresetError("Footswitch \(f) has \(list.count) blocks and knobs: at most \(Preset.switchLimit)") }
        for (f, list) in switches { try blob.replace([3, 8, f - 1], with: Self.encodeSwitch(list, f <= spec.switches.count ? spec.switches[f - 1] : SwitchLook())) }
        try blob.set([10, 8], to: knobs.count)
        // marks a snapshot in use: the unit plays an unmarked one with the current snapshot's block states
        for k in 0..<n where snaps[k][0]?.bool != nil { try blob.set([10, 10, k, 0], to: true) }
        try blob.set([10, 6], to: cur)
    }

    // MARK: Command Center

    static let commandLabels = [1: "MIDI CC", 2: "CC Toggle", 4: "Bank/Prog", 5: "Note On", 6: "MMC", 7: "Ext Amp",
                                        12: "Hotkey", 14: "Preset", 15: "Snapshot", 16: "Looper"]

    /// Commands nobody changed stay as they are. Section 2 holds the current snapshot's settings: only where it did
    /// (some of Line 6's presets have theirs there alone) does it follow to another snapshot.
    private mutating func showCommands(of snapshot: Int, was old: MPValue) throws {
        guard let snaps = old[10]?[10]?.array, let cur = old[10]?[6]?.int, cur != snapshot, snaps.indices.contains(cur), snaps.indices.contains(snapshot) else { return }
        func values(_ k: Int, _ source: Int) -> [MPValue]? { snaps[k][1]?.array?.first { $0[0] == .int(source) }?[2]?.array }
        for s in 0..<Self.commandSources {
            guard let v = values(snapshot, s), let shown = old[2]?[1]?[s]?.array, shown == values(cur, s) else { continue }
            for (i, x) in v.enumerated() { try blob.set([2, 1, s, i], to: x) }
        }
    }

    private mutating func applyCommands(_ spec: PresetSpec) throws {
        let body = try blob.body(), cmds = spec.commands
        guard let types = body[2]?[0]?.array, types.count == Self.commandSources, body[2]?[1]?.array != nil,
              let snaps = body[10]?[10]?.array else {
            if !cmds.isEmpty { throw PresetError("this base preset has no Command Center section") }
            return
        }
        if cmds.isEmpty, types.allSatisfy({ $0 == .int(0) }) { return }
        let room = snaps.first?[1]?.array?.count ?? 0
        guard cmds.count <= room else { throw PresetError("at most \(room) Command Center commands in a preset") }
        guard Set(cmds.map(\.source)).count == cmds.count else { throw PresetError("one Command Center command per source") }
        for c in cmds {
            guard (0..<Self.commandSources).contains(c.source), (1..<22).contains(c.type), c.values.count == snaps.count,
                  c.values.allSatisfy({ $0.count == Self.commandValues && $0.allSatisfy((0...255).contains) }) else {
                throw PresetError("Command Center source \(c.source): not a command the unit can store")
            }
        }
        let bySource = Dictionary(uniqueKeysWithValues: cmds.map { ($0.source, $0) })
        for s in 0..<Self.commandSources {
            try blob.set([2, 0, s], to: bySource[s]?.type ?? 0)
            for i in 0..<Self.commandValues { try blob.set([2, 1, s, i], to: bySource[s]?.values[spec.snapshot][i] ?? 0) }
        }
        let empty = MPValue.array([.int(Self.commandSources), .bool(false), .array(Array(repeating: .int(0), count: Self.commandValues))])
        for k in snaps.indices {
            let list = cmds.map { MPValue.array([.int($0.source), .bool(false), .array($0.values[k].map(MPValue.int))]) }
            try blob.replace([10, 10, k, 1], with: .array(list + Array(repeating: empty, count: room - list.count)))
        }
    }
}

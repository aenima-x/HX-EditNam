import Foundation

/// What the unit's DSP makes of a preset.
public struct DSPLoad: Equatable, Sendable {
    /// Percent, `overlays`' copying included.
    public var total: Double
    public var overlays: Int
    public var copying: Double
}

extension Preset {
    /// Amps and preamps together, and cabs, that the unit takes in one preset.
    public static let ampLimit = 3, cabLimit = 2
    /// This repo's effects that share one region of DSP code memory, by the stock model each takes over. With two or
    /// more in a preset the unit copies each one in every time it runs, a load its declared costs leave out: five
    /// together, 89% by those costs, locked a unit up.
    static let overlayHosts: Set = [
        "HD2_DistBitcrusherMono", "HD2_DistPocketFuzzMono", "HD2_DistTycoctaviaFuzzMono", "VIC_PitchBoctaverMono", "VIC_DelayRatchetMono",
        "HD2_PitchTwinHarmonyMono", "HD2_DelaySweepEchoMono", "HD2_DelaySwellVintageDigitalMono", "L6PhazeEko", "HD2_DistMegaphoneMono"]
    static let overlayCost = 20.0

    static func load(of blocks: [Block], _ lib: ModelLibrary) -> DSPLoad {
        var own = 0.0, overlays = 0
        for b in blocks {
            guard let m = lib[b.model] else { continue }
            own += m.load(stereo: b.stereo)
            if m.addedBy != nil, !b.stereo, let n = m.monoName, overlayHosts.contains(n) { overlays += 1 }
        }
        let copying = overlays >= 2 ? Double(overlays) * overlayCost : 0
        return DSPLoad(total: own + copying, overlays: overlays, copying: copying)
    }
    public func load(_ lib: ModelLibrary) -> DSPLoad { Self.load(of: blocks, lib) }

    /// Why `b` can't go in at `p`, replacing what is there; nil if it can.
    public func fitProblem(_ b: Block, at p: Place, _ lib: ModelLibrary) -> String? {
        guard let m = lib[b.model] else { return "That block isn't in the \(firmware.label)." }
        if let twin = self[Place(path: 1 - p.path, slot: p.slot)] {
            return "Place \(p.slot + 1) is taken by \(lib[twin.model]?.name ?? "a block") on \(p.path == 1 ? "path A" : "path B"): each place holds one block, on either path."
        }
        let others = places.filter { $0 != p }.compactMap { self[$0] }
        if others.count >= Self.slots {
            return "The preset already has \(Self.slots) blocks, the unit's limit for both paths together. Remove or replace one."
        }
        let before = Self.load(of: others, lib).total, after = Self.load(of: others + [b], lib)
        if after.total > 100 {
            let copying = after.copying > 0 && Self.load(of: [b, b], lib).overlays > 0
                ? " with the overlay copying (\(after.overlays) overlays, \(Int(Self.overlayCost))% each)" : ""
            return "Not enough DSP: \(m.name)\(b.stereo ? " (stereo)" : "") needs ≈ \((after.total - before).fixed(1))%\(copying), \(max(0, 100 - before).fixed(1))% is free."
        }
        func count(_ of: (EffectModel) -> Bool) -> Int { others.filter { lib[$0.model].map(of) ?? false }.count }
        if m.isAmp, count(\.isAmp) >= Self.ampLimit { return "The unit takes at most \(Self.ampLimit) amps and preamps per preset." }
        if m.isCab, count(\.isCab) >= Self.cabLimit { return "The unit takes at most \(Self.cabLimit) cabs per preset." }
        return nil
    }

    // MARK: Editing

    public mutating func place(_ b: Block, at p: Place, _ lib: ModelLibrary) throws {
        if let why = fitProblem(b, at: p, lib) { throw PresetError(why) }
        changePathB { $0[p] = b }
    }
    public mutating func remove(at p: Place) { changePathB { $0[p] = nil } }

    /// Moves a block, trading places with the one already there.
    public mutating func move(_ from: Place, to: Place) throws {
        guard from != to else { return }
        func clash(_ p: Place, leaving: Place) -> Bool {
            let twin = Place(path: 1 - p.path, slot: p.slot)
            return self[twin] != nil && twin != leaving
        }
        if clash(to, leaving: from) || (self[to] != nil && clash(from, leaving: to)) {
            throw PresetError("Each place holds one block, on path A or path B: place \(to.slot + 1) is taken.")
        }
        changePathB { let b = $0[from]; $0[from] = $0[to]; $0[to] = b }
    }

    /// Path B's tightest split and merge: before its first block, after its last.
    var pathBSpan: (split: Int, merge: Int)? {
        let used = rows[1].indices.filter { rows[1][$0] != nil }
        return used.first.map { ($0 + 1, used.last! + 2) }
    }
    /// The split and merge follow path B's blocks: a path B that hugged them keeps hugging them, one widened by hand
    /// only grows.
    private mutating func changePathB(_ change: (inout Preset) -> Void) {
        let before = pathBSpan, tight = before.map { $0 == (split, merge) } ?? true
        change(&self)
        guard let after = pathBSpan else { return }
        split = tight ? after.split : min(split, after.split)
        merge = tight ? after.merge : max(merge, after.merge)
    }
    /// Set by hand where path B leaves and rejoins path A; its blocks always stay between the two.
    public mutating func setRouting(split s: Int? = nil, merge m: Int? = nil) {
        let span = pathBSpan
        if let s { split = min(max(1, s), span?.split ?? Self.slots, merge - 1) }
        if let m { merge = max(min(Self.slots + 1, m), span?.merge ?? 2, split + 1) }
    }

    /// Moves blocks right until each place holds one, for presets with blocks on both paths at the same place (HX Edit
    /// allows it). Returns how many moved.
    mutating func stagger() -> Int {
        let slots = Self.slots
        guard (0..<slots).contains(where: { rows[0][$0] != nil && rows[1][$0] != nil }) else { return 0 }
        let list = (0..<slots).flatMap { i in (0..<2).compactMap { p in rows[p][i].map { (p, i, $0) } } }
        guard list.count <= slots else { return 0 }      // over the limit anyway: left for the person to sort out
        var new = Array(repeating: [Block?](repeating: nil, count: slots), count: 2), next = 0, moved = 0
        for (k, (p, i, b)) in list.enumerated() {
            let c = min(max(next, i), slots - (list.count - k))
            if c != i { moved += 1 }
            new[p][c] = b
            next = c + 1
        }
        rows = new
        if let s = pathBSpan { split = s.split; merge = s.merge }
        return moved
    }

    public mutating func setStereo(_ stereo: Bool, at p: Place, _ lib: ModelLibrary) throws {
        guard var b = self[p], let m = lib[b.model], stereo ? m.hasStereo : m.hasMono, b.stereo != stereo else { return }
        b.stereo = stereo
        if stereo, let why = fitProblem(b, at: p, lib) { throw PresetError(why) }
        for k in m.knobs {
            if k.stereoDefault != nil, b.values[k.id] == k.defaultValue(stereo: !stereo) { b.values[k.id] = k.defaultValue(stereo: stereo) }
            if case .number(let v)? = b.values[k.id], v > k.maximum(stereo: stereo).double { b.values[k.id] = k.maximum(stereo: stereo) }
        }
        self[p] = b
    }

    // MARK: Footswitches

    /// Whether anything is on footswitch `f`, 1...6.
    public func usesSwitch(_ f: Int) -> Bool {
        commands.contains { $0.source == f + 5 && $0.type != 0 } || blocks.contains { b in
            b.footswitch == f || b.controllers.values.contains { if case .range(let s, _, _, _) = $0 { s.footswitch == f } else { false } }
        }
    }
    /// A label or colour goes with the last thing on its switch.
    public mutating func clearUnusedSwitches() {
        for i in switches.indices where !usesSwitch(i + 1) { switches[i] = SwitchLook() }
    }

    // MARK: Snapshots

    public mutating func toggleBlock(at p: Place) {
        guard var b = self[p] else { return }
        let on = !b.states[snapshot]
        if b.snapshotBypass { b.states[snapshot] = on } else { b.states = Array(repeating: on, count: Self.snapshotCount) }
        self[p] = b
    }
    public mutating func setSnapshotBypass(_ on: Bool, at p: Place) {
        guard var b = self[p] else { return }
        b.snapshotBypass = on
        // kept the same everywhere: different states with snapshot bypass off froze the unit
        if !on { b.states = Array(repeating: b.states[snapshot], count: Self.snapshotCount) }
        self[p] = b
    }
    public mutating func selectSnapshot(_ k: Int) {
        guard (0..<Self.snapshotCount).contains(k) else { return }
        snapshot = k
        for p in places {
            for case (let id, .snapshots(let v)) in self[p]?.controllers ?? [:] { self[p]!.values[id] = v[k] }
        }
    }

    /// Whether a knob can take a controller. The loopers' can't, nor NAM's Model: the unit would change the slot number
    /// without loading the capture.
    public func takesController(_ k: Knob, of b: Block, _ lib: ModelLibrary) -> Bool {
        lib.parameterIndex(k, of: b) != nil && !lib.isShortLooper(b) && !lib.isNAMModel(k, of: b)
    }

    /// Sets a knob in the current snapshot. On Snapshot 1 a knob without a controller changes in all of them; on the
    /// others it gets a value of its own there, the rest keeping the old one. Returns true when that just happened.
    @discardableResult
    public mutating func setValue(_ v: KnobValue, of k: Knob, at p: Place, _ lib: ModelLibrary) -> Bool {
        guard var b = self[p] else { return false }
        var split = false
        if b.controllers[k.id] == nil, snapshot > 0, v != b.value(k), takesController(k, of: b, lib) {
            b.controllers[k.id] = .snapshots(Array(repeating: b.value(k), count: Self.snapshotCount))
            split = true
        }
        b.values[k.id] = v
        if case .snapshots(var vals)? = b.controllers[k.id] {
            vals[snapshot] = v
            b.controllers[k.id] = .snapshots(vals)
        }
        self[p] = b
        return split
    }

    /// Gives the knob a controller over its whole range, or none.
    public mutating func setController(_ source: ControlSource?, of k: Knob, at p: Place, _ lib: ModelLibrary) {
        guard var b = self[p], takesController(k, of: b, lib) else { return }
        b.controllers[k.id] = switch source {
        case nil: nil
        case .snapshots: .snapshots(Array(repeating: b.value(k), count: Self.snapshotCount))
        case let s?: .range(s, min: k.min, max: k.maximum(stereo: b.stereo), cc: s == .midi ? 1 : nil)
        }
        self[p] = b
    }

    // MARK: Firmware

    /// Changes the firmware the preset is for, taking out the blocks it doesn't have. Returns how many went.
    public mutating func adapt(to lib: ModelLibrary) -> Int {
        firmware = lib.firmware
        var lost = 0
        for p in places {
            guard let b = self[p] else { continue }
            if lib[b.model]?.firmwareName(stereo: b.stereo) == nil { self[p] = nil; lost += 1 }
        }
        return lost
    }
}

extension ModelLibrary {
    func firmwareName(of b: Preset.Block) -> String? { self[b.model]?.firmwareName(stereo: b.stereo) }
    /// The 6-Switch and 1-Switch loopers: a preset keeps only their first four knobs.
    public func isShortLooper(_ b: Preset.Block) -> Bool { firmwareName(of: b).map(PresetBuilder.shortLoopers.contains) ?? false }
    /// NAM A2 Lite's choice of capture.
    public func isNAMModel(_ k: Knob, of b: Preset.Block) -> Bool { k.id == "Index" && k.picksIR && self[b.model]?.name == "NAM A2 Lite" }
    /// The firmware's number for a knob; nil for one that isn't a firmware parameter.
    func parameterIndex(_ k: Knob, of b: Preset.Block) -> Int? {
        firmwareName(of: b).flatMap { table[$0] }?.params.firstIndex { $0.name == k.id }
    }
}

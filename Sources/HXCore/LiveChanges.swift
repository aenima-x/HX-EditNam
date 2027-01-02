import Foundation

/// A change the unit makes to the preset it's playing, at once.
public enum LiveChange: Equatable, Sendable {
    /// `knob`: the firmware's number for it.
    case knob(position: Int, knob: Int, value: MPValue)
    case on(position: Int, Bool)
    /// Goes to a snapshot, 0...3.
    case snapshot(Int)
    case snapshotName(Int, String)

    /// What it changes: a later change of the same thing takes its place.
    public enum Target: Hashable, Sendable { case knob(Int, Int), on(Int), snapshot, name(Int) }
    public var target: Target {
        switch self {
        case .knob(let p, let k, _): .knob(p, k)
        case .on(let p, _): .on(p)
        case .snapshot: .snapshot
        case .snapshotName(let k, _): .name(k)
        }
    }

    /// Adds a change to those that wait. It takes the place of an earlier one of the same thing, but not across a change of
    /// snapshot: a knob or a block is changed in the snapshot the unit is on.
    public static func add(_ c: LiveChange, to waiting: inout [LiveChange]) {
        let from = waiting.lastIndex { $0.target == .snapshot } ?? 0
        if let i = waiting[from...].firstIndex(where: { $0.target == c.target }), c.target != .snapshot || i == waiting.count - 1 { waiting[i] = c } else { waiting.append(c) }
    }
}

extension Preset {
    public struct Differences: Sendable {
        /// What has a request of its own.
        public var live: [LiveChange] = []
        /// The first thing that hasn't: the unit has to be given the whole preset for it.
        public var rest: String?
        public var isEmpty: Bool { live.isEmpty && rest == nil }
    }

    /// What it takes to turn `playing`, what the unit plays, into this preset. `playing` gets the live changes. The names
    /// don't count.
    public func differences(from playing: inout Preset, _ lib: ModelLibrary) -> Differences {
        var out = Differences()
        func cannot(_ why: String) { if out.rest == nil { out.rest = why } }
        func same(_ a: KnobValue, _ b: KnobValue) -> Bool { a.isNumber == b.isNumber && Float(a.double) == Float(b.double) }
        /// Wherever it is.
        func samePedal(_ a: PedalBypass?, _ b: PedalBypass?) -> Bool {
            var a = a
            if let b { a?.isPast = b.isPast }
            return a == b
        }
        if firmware != playing.firmware { cannot("another firmware") }
        if snapshot != playing.snapshot {
            out.live.append(.snapshot(snapshot))
            playing.selectSnapshot(snapshot)
        }
        for p in places {
            guard let new = self[p], var old = playing[p], new.model == old.model, new.stereo == old.stereo, let m = lib[new.model] else {
                if self[p] != nil || playing[p] != nil { cannot("the blocks") }
                continue
            }
            if new.states[snapshot] != old.states[snapshot] {
                out.live.append(.on(position: p.position, new.states[snapshot]))
                if old.snapshotBypass { old.states[snapshot] = new.states[snapshot] } else { old.states = Array(repeating: new.states[snapshot], count: Self.snapshotCount) }
            }
            for k in m.knobs where !same(new.value(k), old.value(k)) {
                guard let i = lib.parameterIndex(k, of: new), let param = lib.firmwareName(of: new).flatMap({ lib.table[$0]?.params[i] }), !lib.isShortLooper(new) else {
                    cannot("\(m.name)'s \(k.name)")
                    continue
                }
                let v = new.value(k)
                out.live.append(.knob(position: p.position, knob: i, value: PresetBuilder.typed(param.type, v)))
                old.values[k.id] = v
                if case .snapshots(var all)? = old.controllers[k.id] { all[snapshot] = v; old.controllers[k.id] = .snapshots(all) }
            }
            playing[p] = old

            var a = new, b = old
            if a.states != b.states || a.snapshotBypass != b.snapshotBypass { cannot("snapshots") }
            if a.footswitch != b.footswitch || a.midiCC != b.midiCC || !samePedal(a.pedal, b.pedal) { cannot("what turns \(m.name) on and off") }
            // the values were compared above, as the unit keeps them
            for k in m.knobs {
                if case .snapshots(let x)? = a.controllers[k.id], case .snapshots(let y)? = b.controllers[k.id], zip(x, y).allSatisfy(same) {
                    a.controllers[k.id] = nil; b.controllers[k.id] = nil
                }
                if case .range(let s, let lo, let hi, let cc)? = a.controllers[k.id], case .range(let t, let low, let high, let cc2)? = b.controllers[k.id],
                   s == t, cc == cc2, same(lo, low), same(hi, high) {
                    a.controllers[k.id] = nil; b.controllers[k.id] = nil
                }
            }
            if a.controllers != b.controllers { cannot("what moves \(m.name)'s knobs") }
        }
        func sameFlow(_ a: [String: KnobValue], _ b: [String: KnobValue], _ knobs: [Knob]) -> Bool {
            knobs.allSatisfy { same(a[$0.id] ?? $0.default, b[$0.id] ?? $0.default) }
        }
        // with path B empty it doesn't matter where they are, and the unit has them at 0
        let usesB = places.contains { $0.path == 1 && (self[$0] != nil || playing[$0] != nil) }
        if usesB && (split != playing.split || merge != playing.merge) || !sameFlow(splitValues, playing.splitValues, Self.splitKnobs)
            || !sameFlow(mergeValues, playing.mergeValues, Self.mergeKnobs) { cannot("the split and merge") }
        if !sameFlow(outputValues, playing.outputValues, Self.outputKnobs) { cannot("the output") }
        for k in snapshotNames.indices where shownSnapshotName(k) != playing.shownSnapshotName(k) { out.live.append(.snapshotName(k, shownSnapshotName(k))) }
        playing.snapshotNames = snapshotNames
        if switches != playing.switches { cannot("footswitch labels") }
        if commands != playing.commands { cannot("commands") }
        return out
    }

    /// A snapshot's name as the unit gets it.
    public func shownSnapshotName(_ k: Int) -> String { String((snapshotNames[k].isEmpty ? "SNAPSHOT \(k + 1)" : snapshotNames[k]).prefix(Self.snapshotNameLimit)) }

    /// Takes over what changed on the unit, whose preset went from `old` to `new`, and leaves the rest as it is here. False, with
    /// nothing changed, when that isn't only what has a request of its own, or a block isn't here any more.
    public mutating func takeOver(from old: Preset, to new: Preset, _ lib: ModelLibrary) -> Bool {
        var o = old, out = self
        guard new.differences(from: &o, lib).rest == nil else { return false }
        if old.snapshot != new.snapshot { out.selectSnapshot(new.snapshot) }
        for k in snapshotNames.indices where old.snapshotNames[k] != new.snapshotNames[k] { out.snapshotNames[k] = new.snapshotNames[k] }
        for p in places {
            guard let a = old[p], let b = new[p], let m = lib[b.model] else { continue }
            let knobs = m.knobs.filter { Float(a.value($0).double) != Float(b.value($0).double) }
            guard a.states != b.states || !knobs.isEmpty else { continue }
            guard var mine = out[p], mine.model == b.model, mine.stereo == b.stereo else { return false }
            if a.states != b.states { mine.states = b.states }
            for k in knobs {
                mine.values[k.id] = b.value(k)
                if case .snapshots? = mine.controllers[k.id], case .snapshots(let v)? = b.controllers[k.id] { mine.controllers[k.id] = .snapshots(v) }
            }
            out[p] = mine
        }
        self = out
        return true
    }
}

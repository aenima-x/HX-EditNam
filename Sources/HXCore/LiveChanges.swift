import Foundation

/// A change the unit makes to the preset it's playing, at once.
public enum LiveChange: Equatable, Sendable {
    /// `knob`: the firmware's number for it.
    case knob(position: Int, knob: Int, value: MPValue)
    case on(position: Int, Bool)

    /// What it changes: a later change of the same thing takes its place.
    public struct Target: Hashable, Sendable { let position: Int, knob: Int? }
    public var target: Target {
        switch self {
        case .knob(let p, let k, _): Target(position: p, knob: k)
        case .on(let p, _): Target(position: p, knob: nil)
        }
    }
}

extension Preset {
    public struct Differences: Sendable {
        /// What can be changed while it plays.
        public var live: [LiveChange] = []
        /// The first thing that can't: the preset has to be stored and loaded again for it.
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
        if snapshot != playing.snapshot { cannot("another snapshot") }
        for p in places {
            guard let new = self[p], var old = playing[p], new.model == old.model, new.stereo == old.stereo, let m = lib[new.model] else {
                if self[p] != nil || playing[p] != nil { cannot("the blocks") }
                continue
            }
            guard snapshot == playing.snapshot else { continue }
            if new.states[snapshot] != old.states[snapshot] {
                out.live.append(.on(position: p.position, new.states[snapshot]))
                if old.snapshotBypass { old.states[snapshot] = new.states[snapshot] } else { old.states = Array(repeating: new.states[snapshot], count: Self.snapshotCount) }
            }
            for k in m.knobs where !same(new.value(k), old.value(k)) {
                // an IR's slot goes with the IR's own mark in the preset; NAM's Model is only a number
                guard let i = lib.parameterIndex(k, of: new), let param = lib.firmwareName(of: new).flatMap({ lib.table[$0]?.params[i] }), !k.picksIR || lib.isNAMModel(k, of: new), !lib.isShortLooper(new) else {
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
        if split != playing.split || merge != playing.merge || !sameFlow(splitValues, playing.splitValues, Self.splitKnobs)
            || !sameFlow(mergeValues, playing.mergeValues, Self.mergeKnobs) { cannot("the split and merge") }
        if snapshotNames != playing.snapshotNames { cannot("snapshot names") }
        if switches != playing.switches { cannot("footswitch labels") }
        if commands != playing.commands { cannot("commands") }
        return out
    }

    /// Takes over what changed on the unit, whose preset went from `old` to `new`, and leaves the rest as it is here. False, with
    /// nothing changed, when that isn't only knobs and blocks on and off, or a block isn't here any more.
    public mutating func takeOver(from old: Preset, to new: Preset, _ lib: ModelLibrary) -> Bool {
        var o = old, out = self
        guard new.differences(from: &o, lib).rest == nil else { return false }
        for p in places {
            guard let a = old[p], let b = new[p], let m = lib[b.model] else { continue }
            let knobs = m.knobs.filter { Float(a.value($0).double) != Float(b.value($0).double) }
            guard a.states != b.states || !knobs.isEmpty else { continue }
            guard var mine = self[p], mine.model == b.model, mine.stereo == b.stereo else { return false }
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

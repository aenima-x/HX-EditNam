import Foundation

// Where the expression pedals are is part of what the unit plays, and of what it stores when it is told to: the values of the
// knobs they move, and, for a block one turns on and off, whether the pedal is past the point where it does and what that made
// of the block. Off at the heel is "off, not past" and also "on, past". (Seen on a unit on 2026-12-30.)

extension Preset.Block {
    /// Whether the block plays with the pedal pushed, rather than at the heel. Nil without a pedal, or with one that doesn't just
    /// change the block to the opposite.
    public func playsPushed(in snapshot: Int) -> Bool? {
        guard let pedal, pedal.changesToOpposite else { return nil }
        return states[snapshot] == pedal.isPast
    }
    fileprivate mutating func movePedal(past: Bool, in snapshot: Int) {
        guard let p = pedal, p.changesToOpposite, p.isPast != past else { return }
        pedal!.isPast = past
        for k in states.indices where !snapshotBypass || k == snapshot { states[k].toggle() }
    }
}

extension Preset {
    /// An expression pedal turning the block on and off. A block that gets one is off at the heel, as Line 6's wahs are.
    public mutating func setPedal(_ source: ControlSource?, at p: Place) {
        guard var b = self[p], b.pedal?.source != source else { return }
        if b.pedal == nil { b.states = Array(repeating: false, count: Self.snapshotCount) }
        b.pedal = source.map { PedalBypass($0) }
        self[p] = b
    }
    /// In every snapshot.
    public mutating func setPlaysPushed(_ pushed: Bool, at p: Place) {
        guard var b = self[p], let pedal = b.pedal, pedal.changesToOpposite else { return }
        b.states = b.states.indices.map { k in
            let isPast = pedal.isPast && (!b.snapshotBypass || k == snapshot)
            return isPast == pushed
        }
        self[p] = b
    }

    /// The same preset with the pedals where they are in `other`, as far as the two agree on what they do. What is left between
    /// the two is what someone changed.
    public mutating func movePedals(as other: Preset) {
        for p in places {
            guard var b = self[p], let o = other[p], b.model == o.model, b.stereo == o.stereo else { continue }
            if let a = b.pedal, let c = o.pedal, a.source == c.source { b.movePedal(past: c.isPast, in: snapshot) }
            for case (let id, .range(let source, _, _, _)) in b.controllers where source == .exp1 || source == .exp2 {
                if case .range(source, _, _, _)? = o.controllers[id], let v = o.values[id] { b.values[id] = v }
            }
            if b != self[p] { self[p] = b }
        }
    }
    /// As a preset is stored: with no block changed by a pedal.
    var withPedalsAtHeel: Preset {
        var out = self
        for p in places { if var b = self[p], b.pedal?.isPast == true { b.movePedal(past: false, in: snapshot); out[p] = b } }
        return out
    }
}

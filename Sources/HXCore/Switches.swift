import Foundation

extension SwitchLook {
    /// HX Edit's names for the LED's colours; a colour's number is its place here. Presets read from a unit have 2-9, and
    /// their labels go with the names ("RECORD" is 2, "PLAY" is 6).
    public static let colours = ["Auto Color", "White", "Red", "Dark Orange", "Light Orange", "Yellow", "Green", "Turquoise", "Blue", "Violet", "Pink", "Off"]
}

extension ControlSource {
    /// 1...6.
    public init?(footswitch f: Int) {
        guard let s = Self.allCases.first(where: { $0.footswitch == f }) else { return nil }
        self = s
    }
}

/// Something a footswitch does: turning a block on and off, or moving one of its knobs between two values.
public struct SwitchUse: Hashable, Sendable {
    public var place: Preset.Place
    /// Nil: the block's on/off.
    public var knob: String?
    public init(place: Preset.Place, knob: String? = nil) { self.place = place; self.knob = knob }
}

/// A knob on a footswitch is always at one of its two values: so it was in all of a unit's presets. `min` is the one it has
/// with the switch off, which is how a preset is stored.
extension Preset {
    /// Blocks and knobs one switch takes (HX Edit's guide). The numbers its entries go by run out with more, and two with the
    /// same one froze the unit.
    public static let switchLimit = 8
    /// The first switch with more than it takes.
    public var overfullSwitch: Int? { (1...Self.switchCount).first { switchUses($0) > Self.switchLimit } }

    /// What footswitch `f` does, in the chain's order.
    public func uses(ofSwitch f: Int, _ lib: ModelLibrary) -> [SwitchUse] {
        places.flatMap { p -> [SwitchUse] in
            guard let b = self[p] else { return [] }
            let knobs = (lib[b.model]?.knobs ?? []).filter { if case .range(let s, _, _, _)? = b.controllers[$0.id] { s.footswitch == f } else { false } }
            return (b.footswitch == f ? [SwitchUse(place: p)] : []) + knobs.map { SwitchUse(place: p, knob: $0.id) }
        }
    }

    /// Puts a knob on a footswitch: from the value it has to the farther end, or between the two it had on another switch.
    public mutating func setSwitch(_ f: Int, of k: Knob, at p: Place, _ lib: ModelLibrary) {
        guard var b = self[p], let s = ControlSource(footswitch: f), takesController(k, of: b, lib) else { return }
        if case .range(let old, let lo, let hi, _)? = b.controllers[k.id], old.footswitch != nil { b.controllers[k.id] = .range(s, min: lo, max: hi, cc: nil) } else {
            let v = b.value(k), lo = k.min, hi = k.maximum(stereo: b.stereo)
            let other: KnobValue = k.kind == .toggle ? .bool(!v.isOn) : v.double - lo.double > hi.double - v.double ? lo : hi
            b.controllers[k.id] = .range(s, min: v, max: other, cc: nil)
        }
        self[p] = b
    }
    /// Changes one of the two values; the knob goes along if it is at that one.
    public mutating func setSwitchValue(_ v: KnobValue, pressed: Bool, of k: Knob, at p: Place) {
        guard var b = self[p], case .range(let s, let lo, let hi, let cc)? = b.controllers[k.id] else { return }
        let atRest = Self.same(b.value(k), lo) || !Self.same(b.value(k), hi)
        b.controllers[k.id] = pressed ? .range(s, min: lo, max: v, cc: cc) : .range(s, min: v, max: hi, cc: cc)
        if atRest != pressed { b.values[k.id] = v }
        self[p] = b
    }
    /// Turning a knob, as `setValue`. On a footswitch, the value it is at changes with it.
    @discardableResult
    public mutating func turn(_ v: KnobValue, of k: Knob, at p: Place, _ lib: ModelLibrary) -> Bool {
        guard let b = self[p], case .range(let s, let lo, let hi, _)? = b.controllers[k.id], s.footswitch != nil else { return setValue(v, of: k, at: p, lib) }
        setSwitchValue(v, pressed: !Self.same(b.value(k), lo) && Self.same(b.value(k), hi), of: k, at: p)
        return false
    }
    public mutating func remove(_ u: SwitchUse) {
        if let k = u.knob { self[u.place]?.controllers[k] = nil } else { self[u.place]?.footswitch = nil }
    }
    private static func same(_ a: KnobValue, _ b: KnobValue) -> Bool { Float(a.double) == Float(b.double) }
}

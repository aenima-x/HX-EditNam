import Foundation
@testable import MadeUpUnit
@testable import HXCore

let catalog = try! Catalog.bundled()
let libraries = Dictionary(uniqueKeysWithValues: Firmware.allCases.map { ($0, ModelLibrary(catalog, firmware: $0, realNames: true, lowerCharges: true)) })

/// A repeatable random source, so a failure can be run again.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {                        // SplitMix64
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
    mutating func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &self) < p }
    mutating func pick<C: RandomAccessCollection>(_ c: C) -> C.Element { c.randomElement(using: &self)! }
}

let irMD5s = Dictionary(uniqueKeysWithValues: (1...128).map { ($0, String(format: "%032x", $0 * 7919)) })

func randomValue(_ k: Knob, stereo: Bool, _ r: inout Seeded) -> KnobValue {
    let lo = k.min.double, hi = max(lo, k.maximum(stereo: stereo).double)
    switch k.kind {
    case .toggle: return .bool(r.chance(0.5))
    case .whole: return .number(Double(Int.random(in: Int(lo)...Int(hi), using: &r)))
    case .decimal: return .number(r.chance(0.1) ? r.pick([lo, hi]) : (Double.random(in: lo...max(hi, lo), using: &r) * 1e4).rounded() / 1e4)
    }
}

/// Random blocks that fit, on both paths, with controllers, switches, snapshots and commands.
func randomPreset(_ lib: ModelLibrary, _ r: inout Seeded) -> Preset {
    var p = Preset(firmware: lib.firmware)
    p.name = "Test \(Int.random(in: 0..<1000, using: &r))"
    p.snapshotNames = (0..<4).map { r.chance(0.5) ? "Año \($0)" : "SNAPSHOT \($0 + 1)" }
    let commandSwitches = Set((1...6).filter { _ in r.chance(0.2) })
    let freeSwitches = (1...6).filter { !commandSwitches.contains($0) }
    for _ in 0..<Int.random(in: 1...9, using: &r) {
        let at = r.pick(p.places), m = r.pick(lib.models)
        var b = Preset.Block(m, stereo: r.chance(0.5))
        for k in m.knobs where !k.stereoOnly || b.stereo { b.values[k.id] = randomValue(k, stereo: b.stereo, &r) }
        b.states = (0..<4).map { _ in r.chance(0.6) }
        if r.chance(0.2) { b.snapshotBypass = false; b.states = Array(repeating: r.chance(0.5), count: 4) }
        if r.chance(0.5), let f = freeSwitches.randomElement(using: &r) { b.footswitch = f }
        if r.chance(0.2) { b.midiCC = Int.random(in: 0...127, using: &r) }
        guard (try? p.place(b, at: at, lib)) != nil else { continue }
        for k in m.knobs where r.chance(0.2) && p.takesController(k, of: b, lib) {
            if r.chance(0.5) {
                b.controllers[k.id] = .snapshots((0..<4).map { _ in randomValue(k, stereo: b.stereo, &r) })
            } else {
                let s = r.pick(ControlSource.allCases.filter { $0 != .snapshots && !($0.footswitch.map(commandSwitches.contains) ?? false) })
                b.controllers[k.id] = .range(s, min: randomValue(k, stereo: b.stereo, &r), max: randomValue(k, stereo: b.stereo, &r),
                                             cc: s == .midi ? Int.random(in: 0...127, using: &r) : nil)
            }
        }
        p[at] = b
    }
    for k in Preset.splitKnobs { p.splitValues[k.id] = randomValue(k, stereo: false, &r) }
    for k in Preset.mergeKnobs { p.mergeValues[k.id] = randomValue(k, stereo: false, &r) }
    for s in 0..<14 where (6...11).contains(s) ? commandSwitches.contains(s - 5) : r.chance(0.1) {
        p.commands.append(.init(source: s, type: Int.random(in: 1..<22, using: &r), values: (0..<4).map { _ in (0..<7).map { _ in Int.random(in: 0...255, using: &r) } }))
    }
    p.selectSnapshot(Int.random(in: 0..<4, using: &r))
    return p
}

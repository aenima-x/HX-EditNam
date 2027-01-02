import Foundation

// HX Edit's preset files (.hlx). There is no description of them from Line 6: the names here are what 44 presets saved on
// an HX Effects, and some 2,000 from its bigger siblings, have in them (docs/TECHNICAL.md).

/// Any JSON value.
enum JSON: Codable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }
    func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
    init(_ v: KnobValue) { self = switch v { case .bool(let b): .bool(b); case .number(let n): .number(n) } }
    static func int(_ n: Int) -> JSON { .number(Double(n)) }

    subscript(_ key: String) -> JSON? { if case .object(let o) = self { o[key] } else { nil } }
    var object: [String: JSON] { if case .object(let o) = self { o } else { [:] } }
    var bool: Bool? { switch self { case .bool(let b): b; case .number(let n): n != 0; default: nil } }
    var double: Double? { switch self { case .number(let n): n; case .bool(let b): b ? 1 : 0; default: nil } }
    var int: Int? { if case .number(let n) = self { Int(exactly: n.rounded()) } else { nil } }
    var text: String? { if case .string(let s) = self { s } else { nil } }
    func value(_ k: Knob) -> KnobValue? {
        if k.kind == .toggle { return bool.map { .bool($0) } }
        return double.map { .number(k.kind == .whole ? $0.rounded() : $0) }
    }
}

private enum Helix {
    static let effects = 2162693
    /// Which `@controller` snapshots are, by device. Footswitches and MIDI come before it.
    static func snapshots(_ device: Int?) -> Int { switch device { case effects: 10; case 2162694: 9; case 2162699: 12; default: 19 } }
    /// `@fs_index` of a block a pedal turns on and off.
    static let pedals = [14: ControlSource.exp1, 15: .exp2]

    /// HX Edit's names for models, where they aren't the firmware's without Mono or Stereo.
    static let names = ["EuclideanDelayMono_Victoria": "Victoria_EuclideanDelay", "EuclideanDelayStereo_Victoria": "Victoria_EuclideanDelay"]
    /// Knobs it spells its own way.
    static func knob(_ id: String, _ firmwareName: String?) -> String {
        id == "Gate Range" ? "Gate_Range" : id == "WowFlutter" && firmwareName?.hasPrefix("HD2_RetroReel") == true ? "WowFluttr" : id
    }
    static func name(_ firmwareName: String) -> String {
        if let n = names[firmwareName] { return n }
        if firmwareName.hasPrefix("HD2_DL4") { return firmwareName }
        guard let m = firmwareName.firstMatch(of: #/^(.*?)(Mono|Stereo)(V\d+)?$/#) else { return firmwareName }
        return String(m.1) + (m.3 ?? "")
    }
    /// `@type`, by the firmware's block type.
    static func type(_ blockType: Int) -> Int {
        switch blockType {
        case 8, 9, 10, 13: 7                                    // with Trails
        case 15: 2                                              // cabs
        case 17: 1                                              // amps and preamps
        case 19, 20: 5                                          // IRs
        case 22: 6                                              // loopers
        case 23: 8                                              // synths
        default: 0
        }
    }
    static func count(_ n: Int, _ what: String) -> String { "\(n) \(what)\(n == 1 ? "" : "s")" }
}

extension Preset {
    /// Opens an .hlx, of the HX Effects or another of the family, as far as the unit can take it. What it can't is told.
    public static func open(helix data: Data, _ lib: ModelLibrary) throws -> Opened {
        guard let file = try? JSONDecoder().decode(JSON.self, from: data), let d = file["data"] else { throw PresetError("That file can't be read.") }
        guard let tone = d["tone"], case .object(let dsp)? = tone["dsp0"] else {
            throw PresetError(file["schema"]?.text == "L6Setlist" ? "That's a setlist: open one of its presets." : "That isn't an HX Edit preset.")
        }
        let device = d["device"]?.int, isOwn = device == Helix.effects
        var out = Opened(preset: Preset(firmware: lib.firmware)), p = Preset(firmware: lib.firmware), notes: [String] = []
        var name = d["meta"]?["name"]?.text ?? p.name
        while name.utf8.count > nameLimit { name.removeLast() }
        p.name = name
        func number(_ key: String) -> Int { key.firstMatch(of: #/\d+$/#).flatMap { Int($0.0) } ?? 0 }

        // snapshots: one that isn't marked as used is as the one it was saved on
        let shown = tone["global"]?["@current_snapshot"]?.int ?? 0
        let snaps = (0..<snapshotCount).map { k in tone["snapshot\(k)"].flatMap { k == shown || $0["@valid"]?.bool == true ? $0 : nil } }
        p.snapshot = (0..<snapshotCount).contains(shown) ? shown : 0
        for k in 0..<snapshotCount { if let n = tone["snapshot\(k)"]?["@name"]?.text, !n.isEmpty { p.snapshotNames[k] = String(n.prefix(snapshotNameLimit)) } }
        let more = (snapshotCount..<8).filter { tone["snapshot\($0)"]?["@valid"]?.bool == true }.count
        if more > 0 { notes.append(Helix.count(more, "snapshot") + " after the fourth") }

        // blocks
        var at: [String: Place] = [:], missing: [String] = [], cabs = 0
        for (key, b) in dsp.filter({ $0.key.hasPrefix("block") }).sorted(by: { number($0.key) < number($1.key) }) {
            guard let id = b["@model"]?.text else { continue }
            if b["@cab"]?.text != nil { cabs += 1 }
            guard let m = lib.helixModel(id, stereo: b["@stereo"]?.bool ?? false) else { missing.append(id); continue }
            let place = Place(path: b["@path"]?.int == 1 ? 1 : 0, slot: b["@position"]?.int ?? -1)
            guard (0..<slots).contains(place.slot), p[place] == nil else { out.skippedBlocks += 1; continue }
            var new = Block(m, stereo: b["@stereo"]?.bool ?? false)
            for (k, v) in b.object {
                guard let knob = m.helixKnob(k), let x = v.value(knob) else { continue }
                new.values[knob.id] = x.limited(to: knob, stereo: new.stereo)
            }
            if let t = b["@trails"]?.bool, let fm = lib.firmwareName(of: new).flatMap({ lib.table[$0] }), Helix.type(m.blockType) == 7 { new.values[fm.trailsName] = .bool(t) }
            let on = b["@enabled"]?.bool ?? true
            new.snapshotBypass = b["@no_snapshot_bypass"]?.bool != true
            new.states = (0..<snapshotCount).map { k in new.snapshotBypass && k != shown ? snaps[k]?["blocks"]?["dsp0"]?[key]?.bool ?? on : on }
            p[place] = new
            at[key] = place
        }
        if !missing.isEmpty { notes.append("\(Helix.count(missing.count, "block")) the \(lib.firmware.label) doesn't have (\(missing.map(lib.helixTitle).joined(separator: ", ")))") }
        if cabs > 0 { notes.append(Helix.count(cabs, "cab") + " linked to an amp") }
        let second = (tone["dsp1"]?.object ?? [:]).keys.filter { $0.hasPrefix("block") }.count
        if second > 0 { notes.append(Helix.count(second, "block") + " on the second DSP, which the unit doesn't have") }

        for k in outputKnobs { if let v = dsp["outputA"]?[k.id]?.value(k) { p.outputValues[k.id] = v.limited(to: k, stereo: false) } }
        // the split and merge
        for (k, v) in dsp["split"]?.object ?? [:] { if let n = splitKnobs.first(where: { $0.id == k }) { p.splitValues[k] = v.value(n) } }
        for (k, v) in dsp["join"]?.object ?? [:] { if let n = mergeKnobs.first(where: { $0.id == k }) { p.mergeValues[k] = v.value(n) } }
        if !p.rows[1].allSatisfy({ $0 == nil }) {
            if let t = dsp["split"]?["@model"]?.text, t != "HD2_AppDSPFlowSplitY" { notes.append("the kind of split (the unit gets a Y)") }
            let span = p.pathBSpan!
            p.split = min(span.split, max(1, (dsp["split"]?["@position"]?.int ?? 0) + 1))
            p.merge = max(span.merge, min(slots + 1, (dsp["join"]?["@position"]?.int ?? slots) + 1))
        }
        if dsp["inputA"]?["noiseGate"]?.bool == true { notes.append("the input's noise gate") }
        if let t = tone["global"]?["@tempo"]?.double, abs(t - 120) > 0.05 { notes.append("the tempo (\(t.fixed(1)))") }

        // what moves the knobs
        var foreign = 0, midi = 0, other = 0
        for (key, knobs) in (tone["controller"]?["dsp0"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let place = at[key], var b = p[place], let m = lib[b.model] else { other += at[key] == nil && !key.hasPrefix("block") ? knobs.object.count : 0; continue }
            for (id, c) in knobs.object {
                guard let k = m.helixKnob(id), let n = c["@controller"]?.int, p.takesController(k, of: b, lib) else { other += 1; continue }
                func limit(_ x: String, _ d: KnobValue) -> KnobValue { c[x]?.value(k)?.limited(to: k, stereo: b.stereo) ?? d }
                func range(_ s: ControlSource, cc: Int? = nil) -> Controller { .range(s, min: limit("@min", k.min), max: limit("@max", k.maximum(stereo: b.stereo)), cc: cc) }
                switch n {
                case 1: b.controllers[k.id] = range(.exp1)
                case 2: b.controllers[k.id] = range(.exp2)
                case Helix.snapshots(device):
                    let v = (0..<snapshotCount).map { s in
                        snaps[s]?["controllers"]?["dsp0"]?[key]?[id]?["@value"]?.value(k)?.limited(to: k, stereo: b.stereo) ?? b.value(k)
                    }
                    b.controllers[k.id] = .snapshots(v)
                    b.values[k.id] = v[p.snapshot]
                case 3...8 where isOwn:
                    let s = ControlSource(number: n)!
                    b.controllers[k.id] = range(s)
                    p.switches[s.footswitch! - 1].take(c)
                case 9 where isOwn:
                    if let cc = c["@cc"]?.int, (0...127).contains(cc) { b.controllers[k.id] = range(.midi, cc: cc) } else { midi += 1 }
                default: if c["@fs_enabled"] != nil { foreign += 1 } else { other += 1 }
                }
            }
            p[place] = b
        }
        for (key, f) in tone["footswitch"]?["dsp0"]?.object ?? [:] {
            guard let place = at[key], let n = f["@fs_index"]?.int else { continue }
            if let s = Helix.pedals[n], let w = f["@wait"]?.int {
                p[place]!.pedal = PedalBypass(s, behavior: f["@behavior"]?.int ?? 0, position: f["@position"]?.int ?? 5, wait: w, isPast: f["@overthresh"]?.bool ?? false)
            } else if isOwn, (1...switchCount).contains(n) {
                p[place]!.footswitch = n
                p.switches[n - 1].take(f)
            } else { foreign += 1 }
        }

        // Command Center
        var commands = 0
        for (key, c) in tone.object where key.hasPrefix("command") {
            let source = key.hasPrefix("commandInst") ? number(key) - 1 : key.hasPrefix("commandFS") && isOwn ? number(key) + 5 : -1
            guard Command.sources.contains(source), let type = c["@command"]?.int, let kind = CommandKind[type], kind.source == Command.sourceKind(source),
                  kind.settings.allSatisfy({ $0.key != nil }) else { commands += 1; continue }
            var new = Command(source: source, kind: kind)
            for k in 0..<snapshotCount {
                let from = snaps[k]?["commands"]?[key] ?? c
                for (i, s) in kind.settings.enumerated() {
                    // MMC's message goes by another name in a snapshot
                    guard let v = (from[s.key!] ?? (s.key == "@message" ? from["@value"] : nil) ?? c[s.key!])?.double.map({ Int($0) }), s.range.contains(v) else { continue }
                    new.values[k][i + 1] = v
                }
                new.values[k] = Command.completed(type, new.values[k])
            }
            p.commands.append(new)
            if source >= 6 { p.switches[source - 6].take(c) }
        }
        p.commands.sort { $0.source < $1.source }

        if foreign > 0 { notes.append(Helix.count(foreign, "footswitch assignment") + ", as the switches of the unit it was made on are others") }
        if midi > 0 { notes.append(Helix.count(midi, "knob") + " moved by MIDI") }
        if other > 0 { notes.append(Helix.count(other, "controller assignment")) }
        if commands > 0 { notes.append(Helix.count(commands, "Command Center command")) }
        p.clearUnusedSwitches()
        out.movedBlocks = p.stagger()
        out.preset = p
        out.notKept = notes
        return out
    }

    /// The preset as an .hlx for HX Edit, and what of it couldn't go in.
    public func helixFile(_ lib: ModelLibrary, date: Date = .now) throws -> (data: Data, leftOut: [String]) { try withPedalsAtHeel.helixFileAsIs(lib, date) }
    private func helixFileAsIs(_ lib: ModelLibrary, _ date: Date) throws -> (data: Data, leftOut: [String]) {
        var dsp: [String: JSON] = [:], controllers: [String: JSON] = [:], switchesOut: [String: JSON] = [:], leftOut: [String] = []
        var states = Array(repeating: [String: JSON](), count: Self.snapshotCount), values = states, commandValues = states
        var used: Set<Int> = [], n = 0

        func look(_ f: Int, _ label: String, _ colour: Int, on: Bool) -> [String: JSON] {
            let s = switches[f - 1]
            var o: [String: JSON] = ["@fs_enabled": .bool(on), "@fs_label": .string(label), "@fs_ledcolor": .int(colour), "@fs_momentary": .bool(s.momentary)]
            if used.insert(f).inserted { o["@fs_primary"] = .bool(true) }
            if let l = s.label { o["@fs_customlabel"] = .string(l) }
            if let c = s.colour { o["@fs_customcolor"] = .int(c) }
            return o
        }
        for p in places {
            guard let b = self[p], let m = lib[b.model], let name = lib.firmwareName(of: b), let fm = lib.table[name] else { continue }
            if m.takesOver { leftOut.append("\(m.name), which HX Edit doesn't know"); continue }
            let key = "block\(n)"
            n += 1
            var o: [String: JSON] = ["@model": .string(Helix.name(name)), "@position": .int(p.slot), "@path": .int(p.path), "@type": .int(Helix.type(m.blockType)),
                                     "@enabled": .bool(b.states[snapshot]), "@no_snapshot_bypass": .bool(!b.snapshotBypass)]
            if let stereo = lib.isStereoOfTwo(name) { o["@stereo"] = .bool(stereo) }
            if m.isAmp { o["@bypassvolume"] = .int(1) }
            // every parameter, those the unit doesn't show or has for stereo alone too; Trails is always under its own name
            for v in [m.monoName, m.stereoName] { for fp in v.flatMap({ lib.table[$0] })?.params ?? [] { o[Helix.knob(fp.name, name)] = JSON(fp.default) } }
            for k in m.knobs { o[Helix.knob(k.id, name)] = JSON(b.value(k)) }
            if Helix.type(m.blockType) == 7 { o["@trails"] = .bool((b.values[fm.trailsName] ?? .bool(false)).isOn) }
            if fm.hasOwnTrails { o[fm.trailsName] = nil }
            dsp[key] = .object(o)

            var moved: [String: JSON] = [:], own = Array(repeating: [String: JSON](), count: Self.snapshotCount)
            for k in m.knobs {
                guard let c = b.controllers[k.id], takesController(k, of: b, lib) else { continue }
                switch c {
                case .snapshots(let v):
                    moved[Helix.knob(k.id, name)] = .object(["@controller": .int(ControlSource.snapshots.number), "@min": JSON(k.min), "@max": JSON(k.maximum(stereo: b.stereo))])
                    for s in v.indices { own[s][Helix.knob(k.id, name)] = .object(["@fs_enabled": .bool(false), "@value": JSON(v[s])]) }
                case .range(.midi, _, _, _): leftOut.append("\(m.name)'s \(k.name) moved by MIDI")
                case let .range(src, lo, hi, _):
                    var e: [String: JSON] = ["@controller": .int(src.number), "@min": JSON(lo), "@max": JSON(hi)]
                    if let f = src.footswitch { e.merge(look(f, k.name, PresetBuilder.plainColour, on: false)) { _, b in b } }
                    moved[Helix.knob(k.id, name)] = .object(e)
                    for s in own.indices { own[s][Helix.knob(k.id, name)] = .object(["@fs_enabled": .bool(false), "@value": JSON(b.value(k))]) }
                }
            }
            if !moved.isEmpty { controllers[key] = .object(moved) }
            for s in own.indices {
                states[s][key] = .bool(b.states[s])
                if !own[s].isEmpty { values[s][key] = .object(own[s]) }
            }
            if let f = b.footswitch {
                switchesOut[key] = .object(look(f, m.line6Name ?? m.name, PresetBuilder.led(fm.category, on: b.states[snapshot]), on: b.states[snapshot]).merging(["@fs_index": .int(f)]) { a, _ in a })
                if b.pedal != nil { leftOut.append("the pedal that turns \(m.name) on and off, as it has a footswitch too") }
            } else if let e = b.pedal, let i = Helix.pedals.first(where: { $0.value == e.source })?.key {
                switchesOut[key] = .object(["@fs_index": .int(i), "@behavior": .int(e.behavior), "@position": .int(e.position), "@wait": .int(e.wait), "@overthresh": .bool(e.isPast)])
            }
            if b.midiCC != nil { leftOut.append("the MIDI CC that turns \(m.name) on and off") }
        }

        var tone: [String: JSON] = ["dsp1": .object([:])]
        for c in commands where c.type != 0 {
            guard let kind = c.kind, kind.settings.allSatisfy({ $0.key != nil }) else { leftOut.append("the command on \(Command.sourceName(c.source))"); continue }
            let key = c.source < 6 ? "commandInst\(c.source + 1)" : "commandFS\(c.source - 5)"
            func settings(_ s: Int) -> [String: JSON] { Dictionary(uniqueKeysWithValues: kind.settings.enumerated().map { ($1.key!, JSON.int(c.values[s][$0 + 1])) }) }
            var o = settings(snapshot)
            if c.source >= 6 {
                let momentary = o["@fs_momentary"]
                o.merge(look(c.source - 5, PresetBuilder.commandLabels[c.type] ?? kind.name, PresetBuilder.plainColour, on: false)) { _, b in b }
                o["@fs_momentary"] = .bool(momentary?.bool ?? (c.type != 14))
            }
            o["@command"] = .int(c.type)
            tone[key] = .object(o)
            for s in states.indices {
                var v = settings(s)
                if let m = v.removeValue(forKey: "@message") { v["@value"] = m }
                v["@fs_enabled"] = .bool(false)
                commandValues[s][key] = .object(v)
            }
        }

        let hasB = rows[1].contains { $0 != nil }, tempo = (try? base?.body())?[5]?[16]?.number ?? 120
        dsp["inputA"] = .object(["@model": .string("HelixFx_AppDSPFlowInput"), "@input": .int(1)])
        dsp["inputB"] = .object(["@model": .string("HelixFx_AppDSPFlowInput"), "@input": .int(0)])
        dsp["outputA"] = .object(["@model": .string("HelixFx_AppDSPFlowOutput"), "@output": .int(1)]
            .merging(Self.outputKnobs.map { ($0.id, JSON(outputValues[$0.id] ?? $0.default)) }) { a, _ in a })
        dsp["outputB"] = .object(["@model": .string("HelixFx_AppDSPFlowOutput"), "@output": .int(0), "gain": .int(0), "pan": .number(0.5)])
        func flow(_ model: String, _ at: Int, _ knobs: [Knob], _ v: [String: KnobValue]) -> [String: JSON] {
            ["@model": .string(model), "@enabled": .bool(true), "@no_snapshot_bypass": .bool(false), "@position": .int(at)]
                .merging(knobs.map { ($0.id, JSON(v[$0.id] ?? $0.default)) }) { a, _ in a }
        }
        dsp["split"] = .object(flow("HD2_AppDSPFlowSplitY", split - 1, Self.splitKnobs, splitValues).merging(["bypass": .bool(false)]) { a, _ in a })
        dsp["join"] = .object(flow("HD2_AppDSPFlowJoin", merge - 1, Self.mergeKnobs, mergeValues))
        tone["dsp0"] = .object(dsp)
        if !controllers.isEmpty { tone["controller"] = .object(["dsp0": .object(controllers)]) }
        if !switchesOut.isEmpty { tone["footswitch"] = .object(["dsp0": .object(switchesOut)]) }
        let first = places.first { self[$0] != nil && !(lib[self[$0]!.model]?.takesOver ?? true) }
        tone["global"] = .object(["@model": .string("@global_params"), "@current_snapshot": .int(snapshot), "@topology0": .string(hasB ? "SABJ" : "A"), "@topology1": .int(0),
                                  "@tempo": .number(tempo), "@pedalstate": .int(0), "@guitarinputZ": .int(0), "@cursor_dsp": .int(0), "@cursor_group": .string(n > 0 ? "block0" : "inputA"),
                                  "@cursor_path": .int(first?.path ?? 0), "@cursor_position": .int(first?.slot ?? 0), "@DtSelect": .int(2),
                                  "@PowercabMode": .int(0), "@PowercabSelect": .int(2), "@PowercabVoicing": .int(0)])
        for s in 0..<Self.snapshotCount {
            var o: [String: JSON] = ["@name": .string(snapshotNames[s]), "@valid": .bool(true), "@tempo": .number(tempo), "@ledcolor": .int(0), "@pedalstate": .int(0),
                                     "blocks": .object(["dsp0": .object(states[s])])]
            if !values[s].isEmpty { o["controllers"] = .object(["dsp0": .object(values[s])]) }
            if !commandValues[s].isEmpty { o["commands"] = .object(commandValues[s]) }
            tone["snapshot\(s)"] = .object(o)
        }
        // the versions are 3.80's
        let file = JSON.object(["version": .int(6), "schema": .string("L6Preset"), "data": .object([
            "device": .int(Helix.effects), "device_version": .int(0x0380_0000),
            "meta": .object(["name": .string(name.isEmpty ? "New Preset" : name), "application": .string("HX Edit"), "appversion": .int(0x0380_0000), "modifieddate": .int(Int(date.timeIntervalSince1970))]),
            "tone": .object(tone)])])
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try e.encode(file), leftOut)
    }
}

private extension SwitchLook {
    /// A label or colour of its own, of whatever is on the switch.
    mutating func take(_ o: JSON) {
        if let l = o["@fs_customlabel"]?.text, !l.isEmpty { label = l }
        if let c = o["@fs_customcolor"]?.int { colour = c }
        if o["@command"] == nil, let m = o["@fs_momentary"]?.bool { momentary = m }
    }
}
private extension KnobValue {
    func limited(to k: Knob, stereo: Bool) -> KnobValue {
        guard case .number(let v) = self else { return self }
        let lo = k.min.double, hi = max(lo, k.maximum(stereo: stereo).double)
        return .number(min(max(v, lo), hi))
    }
}
private extension FirmwareModel {
    var trailsName: String { hasOwnTrails ? params.last!.name : Knob.trailsID }
}
private extension EffectModel {
    func helixKnob(_ id: String) -> Knob? {
        if let k = knob(id) ?? knobs.first(where: { Helix.knob($0.id, monoName ?? stereoName) == id }) { return k }
        if id.hasPrefix("@") { return nil }
        func plain(_ x: String) -> String { x.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }
        return knobs.first { !$0.id.hasPrefix("@") && plain($0.id) == plain(id) }
    }
}
private extension ModelLibrary {
    /// Line 6's model by HX Edit's name for it. This repo's effects have the names of those they took the place of: not these.
    func helixModel(_ id: String, stereo: Bool) -> EffectModel? {
        let taken = [id + "Mono", id].contains { model(firmwareName: $0)?.takesOver ?? false }
        if taken, !stereo { return nil }
        let names = [id + (stereo ? "Stereo" : "Mono"), id + "Mono", id + "Stereo", id] + Helix.names.filter { $0.value == id && $0.key.contains(stereo ? "Stereo" : "Mono") }.map(\.key)
        if let m = names.lazy.compactMap({ self.model(firmwareName: $0) }).first(where: { !$0.takesOver }) { return m }
        return self[id].flatMap { $0.takesOver ? nil : $0 }
    }
    /// Whether it is the stereo one of a mono and stereo pair; nil without a pair.
    func isStereoOfTwo(_ name: String) -> Bool? {
        if Helix.names[name] != nil { return name.contains("Stereo") }
        guard let m = name.firstMatch(of: #/^(.*?)(Mono|Stereo)(V\d+)?$/#) else { return nil }
        let isStereo = m.2 == "Stereo"
        return table[m.1 + (isStereo ? "Mono" : "Stereo") + (m.3 ?? "")] == nil ? nil : isStereo
    }
    /// "HD2_AmpBrit2204": Brit 2204.
    func helixTitle(_ id: String) -> String {
        id.replacing(#/^[A-Z0-9]+_/#, with: "").replacing(#/([a-z])([A-Z0-9])/#) { "\($0.1) \($0.2)" }
    }
}

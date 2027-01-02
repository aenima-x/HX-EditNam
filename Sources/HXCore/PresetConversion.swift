import Foundation

// Between the editor's preset and the one the unit stores.
extension Preset {
    /// What stops the preset from being sent; empty when nothing does.
    /// `isLive`: it's only to be played, and may be empty.
    public func problems(_ lib: ModelLibrary, isLive: Bool = false) -> [String] {
        var out: [String] = []
        if blocks.isEmpty, !isLive { out.append("Add at least one block first.") }
        for p in places {
            guard let b = self[p], lib.firmwareName(of: b) == nil else { continue }
            out.append("\(lib[b.model]?.name ?? b.model) (path \(p.path == 0 ? "A" : "B"), place \(p.slot + 1)) isn't in the \(lib.firmware.label).")
        }
        let load = load(lib).total
        if load > 100 { out.append("Too much for the unit's DSP (\(load.fixed(1))%): take a block out first.") }
        let models = blocks.compactMap { lib[$0.model] }
        if models.filter(\.isAmp).count > Self.ampLimit { out.append("The unit takes at most \(Self.ampLimit) amps and preamps per preset.") }
        if models.filter(\.isCab).count > Self.cabLimit { out.append("The unit takes at most \(Self.cabLimit) cabs per preset.") }
        if blocks.count > Self.slots { out.append("The unit takes at most \(Self.slots) blocks per preset.") }
        for f in commands.filter({ $0.type != 0 }).map({ $0.source - 5 }) where (1...6).contains(f) {
            let used = blocks.contains { b in
                b.footswitch == f || b.controllers.values.contains { if case .range(let s, _, _, _) = $0 { s.footswitch == f } else { false } }
            }
            if used { out.append("Footswitch \(f) has a block or knob and a Command Center command: a command needs a switch of its own.") }
        }
        if let f = overfullSwitch { out.append("Footswitch \(f) has \(switchUses(f)) blocks and knobs: the unit takes at most \(Self.switchLimit) on one.") }
        if commands.filter({ $0.type != 0 }).count > Self.commandLimit { out.append("The unit takes at most \(Self.commandLimit) commands per preset.") }
        if name.utf8.count > Self.nameLimit { out.append("The preset's name can be at most \(Self.nameLimit) characters.") }
        return out
    }

    public func spec(_ lib: ModelLibrary) -> PresetSpec { withPedalsAtHeel.specAsIs(lib) }
    private func specAsIs(_ lib: ModelLibrary) -> PresetSpec {
        var s = PresetSpec()
        s.name = name.isEmpty ? "New Preset" : name
        s.split = split; s.merge = merge
        s.splitValues = Self.splitKnobs.map { splitValues[$0.id] ?? $0.default }
        s.mergeValues = Self.mergeKnobs.map { mergeValues[$0.id] ?? $0.default }
        s.outputValues = Self.outputKnobs.map { outputValues[$0.id] ?? $0.default }
        s.snapshot = snapshot
        s.snapshotNames = snapshotNames.indices.map(shownSnapshotName)
        s.commands = commands.filter { $0.type != 0 }.map { .init(source: $0.source, type: $0.type, values: $0.values) }
        s.switches = switches
        for p in places {
            guard let b = self[p], let m = lib[b.model], let name = lib.firmwareName(of: b), let fm = lib.table[name] else { continue }
            var values = fm.params.map { fp in m.knob(fp.name).map(b.value) ?? fp.default }
            if fm.addsTrails || fm.btype == FirmwareModel.loopType, let t = b.values[Knob.trailsID] { values.append(t) }
            if fm.btype == FirmwareModel.cabType { values.append(b.values[Knob.micID] ?? .number(0)) }
            s.blocks.append(.init(pos: p.position, model: name, values: values, on: b.states[snapshot], footswitch: b.footswitch,
                                  label: b.footswitch == nil ? nil : String(m.name.prefix(16)), midiBypass: b.midiCC,
                                  snapshotBypass: b.snapshotBypass, states: b.snapshotBypass ? b.states : nil, pedal: b.pedal))
            for k in m.knobs {                       // in the knobs' order, so the same preset always gives the same bytes
                guard let c = b.controllers[k.id], takesController(k, of: b, lib), let i = lib.parameterIndex(k, of: b) else { continue }
                switch c {
                case .snapshots(let v): s.snapshotKnobs.append(.init(pos: p.position, knob: i, values: v))
                case let .range(src, lo, hi, cc):
                    s.controls.append(.init(pos: p.position, knob: i, source: src, min: lo, max: hi, cc: src == .midi ? cc ?? 1 : nil,
                                            label: String(k.name.prefix(16))))
                }
            }
        }
        return s
    }

    /// The bytes to store on the unit. One read from the unit keeps everything the person didn't change, and is the same
    /// bytes when they changed nothing. `other`: what to build any other on, a preset read from the unit (the slot's
    /// own, or 1A's for an empty slot). `rebuilding` builds an unchanged one too, for checking what that would lose. `isLive`:
    /// they're only to be played.
    public func unitBytes(orOn other: PresetBlob, _ lib: ModelLibrary, irMD5s: [Int: String] = [:], rebuilding: Bool = false, isLive: Bool = false) throws -> PresetBlob {
        guard let base else { return try build(on: other, lib, irMD5s: irMD5s, isLive: isLive) }
        if !rebuilding, isAsRead(lib) { return try base.withRouting() }
        if let why = problems(lib, isLive: isLive).first { throw PresetError(why) }
        let commands = Self.commands(in: try base.body()) == commands.filter { $0.type != 0 }
        return try PresetBuilder.build(base: base, spec: spec(lib), table: lib.table, irMD5s: irMD5s, keeping: .init(commands: commands))
    }
    /// Whether it is still what was read from the unit; the name and slot aren't part of it.
    public func isAsRead(_ lib: ModelLibrary) -> Bool {
        guard let base, var p = try? Self.read(base, name: name, lib).preset else { return false }
        p.unitSlot = unitSlot; p.firmware = firmware
        p.movePedals(as: self)
        return p == self
    }
    /// As the web page does it: everything the editor holds is written anew.
    func build(on base: PresetBlob, _ lib: ModelLibrary, irMD5s: [Int: String] = [:], isLive: Bool = false) throws -> PresetBlob {
        if let why = problems(lib, isLive: isLive).first { throw PresetError(why) }
        return try PresetBuilder.build(base: base, spec: spec(lib), table: lib.table, irMD5s: irMD5s)
    }
    /// A preset without blocks, footswitches or commands, for clearing a slot. `problems` refuses one, as the page does, so
    /// that nobody stores it by mistake; the unit has them of its own.
    public static func empty(on base: PresetBlob, _ lib: ModelLibrary) throws -> PresetBlob {
        try PresetBuilder.build(base: base, spec: Preset(firmware: lib.firmware).spec(lib), table: lib.table)
    }

    /// Whether the preset has a block that needs the MD5s of the unit's IRs.
    public func usesIRs(_ lib: ModelLibrary) -> Bool { blocks.contains { lib[$0.model]?.blockType == FirmwareModel.irType } }

    /// The editor's form of a preset read from the unit. The name isn't in the bytes: it comes with the unit's list.
    ///
    /// `likeThePage` leaves out what the web page doesn't read, for the tests.
    public static func read(_ blob: PresetBlob, name: String, _ lib: ModelLibrary) throws -> Opened { try read(blob, name: name, lib, likeThePage: false) }
    /// The preset the unit is playing, unsaved changes included.
    public static func read(running blob: PresetBlob, name: String, _ lib: ModelLibrary) throws -> Opened { try read(blob, name: name, lib, likeThePage: false, running: true) }
    static func read(_ blob: PresetBlob, name: String, _ lib: ModelLibrary, likeThePage: Bool, running: Bool = false) throws -> Opened {
        let body = try blob.body()
        guard let stored = body[0]?[22]?.array, let snaps = body[10]?[10]?.array?.prefix(snapshotCount), !snaps.isEmpty else {
            throw PresetError("the preset has no blocks or snapshots")
        }
        var out = Opened(preset: Preset(firmware: lib.firmware)), models: [Int: (EffectModel, FirmwareModel)] = [:]
        out.preset.name = name
        let cur = body[10]?[6]?.int ?? 0
        out.preset.snapshot = min(max(0, cur), snapshotCount - 1)
        func value(_ v: MPValue, _ k: Knob) -> KnobValue? {
            if let b = v.bool { return .bool(b) }
            return v.number.map { .number(k.kind == .whole ? ($0 + 0.5).rounded(.down) : $0) }
        }

        for (pos, blk) in stored.enumerated() {
            guard let kind = blk[19]?.int, kind == 6 || kind == 7, let d = blk[20] else { continue }
            guard let place = Place(position: pos) else { out.skippedBlocks += 1; continue }
            // kind 7: a looper in the unit's short form
            let short = kind == 7, pid = (short ? d[8] : d[24]?[25])?.int
            guard let name = pid.flatMap({ lib.table.nameByPid[$0] }), let fm = lib.table[name], let m = lib.model(firmwareName: name) else {
                out.unknownBlocks += 1; continue
            }
            var b = Block(m)
            b.stereo = m.stereoName == name
            let on = d[10]?.bool ?? false, vals = (short ? d[7] : d[11])?[4]?.array ?? []
            for (fp, v) in zip(fm.params, vals) { if let k = m.knob(fp.name), let x = value(v, k) { b.values[k.id] = x } }
            if vals.count > fm.params.count {
                let extra = vals[fm.params.count]
                if b.values[Knob.trailsID] != nil { b.values[Knob.trailsID] = .bool(extra.bool ?? (extra.number != 0)) }
                if let k = m.knob(Knob.micID), extra.number != nil { b.values[k.id] = value(extra, k) }
                if fm.btype == FirmwareModel.loopType, let t = extra.bool, !likeThePage { b.values[Knob.trailsID] = .bool(t) }
            }
            for (j, sw) in (body[3]?[8]?.array ?? []).enumerated() {
                if sw.array?.contains(where: { $0[11]?[0] == .int(1) && $0[11]?[8] == .int(pos) }) ?? false { b.footswitch = j + 1 }
            }
            // a snapshot not marked as used plays with the current one's blocks, whatever it stores
            b.states = (0..<snapshotCount).map { k in
                k < snaps.count && !(running && k == cur) && (likeThePage || k == cur || snaps[k][0] != .bool(false)) ? snaps[k][3]?[pos]?[1]?.bool ?? on : on
            }
            if body[10]?[13]?[pos] == .bool(false) { b.snapshotBypass = false; b.states = Array(repeating: on, count: snapshotCount) }
            models[pos] = (m, fm)
            out.preset[place] = b
        }

        // controllers: section 4 has a list per source; their snapshot values are in the snapshots, by the entry's id
        for (n, list) in (body[4]?.array ?? []).enumerated() {
            guard let src = ControlSource(number: n) else { continue }
            for e in list.array ?? [] {
                if let pos = e[1]?[5]?.int, let name = [PresetBuilder.outputPos: "output", PresetBuilder.splitPos: "split", PresetBuilder.mergePos: "merge"][pos] {
                    let note = "\(src.label) moving the \(name)'s knobs"
                    if !out.notKept.contains(note) { out.notKept.append(note) }
                    continue
                }
                guard let c = e[1], let pos = c[5]?.int, let (m, fm) = models[pos], let place = Place(position: pos), var b = out.preset[place] else { continue }
                defer { out.preset[place] = b }
                if src == .midi, c[4] == .int(2) { b.midiCC = c[1]?.int; continue }
                if c[4] == .int(2), !likeThePage, b.pedal == nil, let p = PedalBypass(src, stored: c) { b.pedal = p; continue }
                if c[4] == .int(2) { out.notKept.append("\(src.label) turning \(m.name) on and off"); continue }
                guard let i = c[6]?[29]?.int, fm.params.indices.contains(i), let k = m.knob(fm.params[i].name), !lib.isNAMModel(k, of: b) else { continue }
                if src == .snapshots {
                    let v = (0..<snapshotCount).map { s -> KnobValue in
                        if running, s == out.preset.snapshot { return b.value(k) }
                        let slot = s < snaps.count ? snaps[s][2]?.array?.first { $0[1] != nil && $0[1] == e[0] } : nil
                        return slot?[2].flatMap { value($0, k) } ?? b.value(k)
                    }
                    b.controllers[k.id] = .snapshots(v)
                    b.values[k.id] = v[out.preset.snapshot]
                } else {
                    b.controllers[k.id] = .range(src, min: c[2].flatMap { value($0, k) } ?? k.min, max: c[3].flatMap { value($0, k) } ?? k.max,
                                                 cc: src == .midi ? c[1]?.int : nil)
                }
            }
        }

        for (k, s) in snaps.enumerated() { if let n = s[4]?.text, !n.isEmpty { out.preset.snapshotNames[k] = n } }
        out.preset.commands = commands(in: body)
        if !likeThePage {
            for (j, list) in (body[3]?[8]?.array ?? []).prefix(switchCount).enumerated() { if let e = list[0] { out.preset.switches[j] = SwitchLook(stored: e) } }
            out.preset.clearUnusedSwitches()
            out.preset.base = blob
        }

        func flow(_ pos: Int, _ key: Int) -> MPValue? { pos < stored.count ? stored[pos][20]?[key] : nil }
        func nonZero(_ v: MPValue?) -> Int? { v?.int.flatMap { $0 == 0 ? nil : $0 } }
        let sp = flow(PresetBuilder.splitPos, 15), mg = flow(PresetBuilder.mergePos, 17)
        for (k, v) in zip(splitKnobs, sp?[7]?[4]?.array ?? []) { out.preset.splitValues[k.id] = value(v, k) ?? k.default }
        for (k, v) in zip(mergeKnobs, mg?[7]?[4]?.array ?? []) { out.preset.mergeValues[k.id] = value(v, k) ?? k.default }
        out.preset.outputValues.merge(storedOutput(body)) { _, b in b }
        out.preset.split = min(slots, max(1, nonZero(sp?[13]) ?? 1))
        out.preset.merge = min(slots + 1, max(out.preset.split + 1, nonZero(mg?[13]) ?? slots + 1))
        out.movedBlocks = out.preset.stagger()
        return out
    }

    /// The output's pan and level.
    static func storedOutput(_ body: MPValue) -> [String: KnobValue] {
        let v = body[0]?[22]?[PresetBuilder.outputPos]?[20]?[7]?[4]?.array ?? []
        return Dictionary(uniqueKeysWithValues: zip(outputKnobs, v).compactMap { k, v in v.number.map { (k.id, .number($0)) } })
    }

    private static func commands(in body: MPValue) -> [Command] {
        guard let snaps = body[10]?[10]?.array?.prefix(snapshotCount), !snaps.isEmpty else { return [] }
        return (snaps[0][1]?.array ?? []).compactMap { e in
            guard let src = e[0]?.int, (0..<PresetBuilder.commandSources).contains(src), let type = body[2]?[0]?[src]?.int, type != 0 else { return nil }
            let vals = (0..<snapshotCount).map { s -> [Int] in
                let own = s < snaps.count ? snaps[s][1]?.array?.first { $0[0] == .int(src) }?[2] : nil
                return ((own ?? body[2]?[1]?[src])?.array ?? []).map { $0.int ?? 0 }
            }
            return Command(source: src, type: type, values: vals)
        }
    }
}

extension PresetBlob {
    /// Whether it has any block.
    public var holdsBlocks: Bool { (try? body()[0]?[22]?.array)?.contains(where: PresetBuilder.holdsBlock) ?? true }
}

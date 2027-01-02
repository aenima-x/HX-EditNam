import Foundation
@testable import MadeUpUnit
import Testing
@testable import HXCore

@Suite struct CoreTests {
    @Test func damagedPresetsAreRefusedNotCrashedOn() throws {
        let good = syntheticBase()
        #expect(PresetBlob.looksValid(good))
        #expect(throws: (any Error).self) { try PresetBlob([]) }
        for n in stride(from: 0, to: good.count, by: 13) { #expect(throws: (any Error).self) { try PresetBlob(Array(good.prefix(n))) } }
        // a scrambled one may still parse: whatever it is, reading it must not crash
        var r = Seeded(5)
        for _ in 0..<400 {
            var b = good
            for _ in 0..<Int.random(in: 1...6, using: &r) { b[Int.random(in: 0..<b.count, using: &r)] = UInt8.random(in: 0...255, using: &r) }
            if let blob = try? PresetBlob(b) { _ = try? Preset.read(blob, name: "x", libraries[.amps]!) }
        }
    }

    @Test func sectionOffsetsFollowTheirSections() throws {
        func offsets(_ b: [UInt8]) throws -> [Int] {
            let t = try MessagePack.decode(b, at: MessagePack.decode(b).end).value.bytes!
            return stride(from: 0, to: 48, by: 4).map { Int(t[$0]) | Int(t[$0 + 1]) << 8 }
        }
        func ends(_ b: [UInt8]) throws -> [Int] {
            var o = try MessagePack.decode(b, at: MessagePack.decode(b).end).end + 1
            return try (0..<9).map { _ in o = try MessagePack.decode(b, at: MessagePack.decode(b, at: o).end).end; return o }
        }
        var r = Seeded(2)
        let base = try PresetBlob(syntheticBase()), b = try randomPreset(libraries[.amps]!, &r).build(on: base, libraries[.amps]!, irMD5s: irMD5s).bytes
        #expect(b.count != base.bytes.count)
        let stored = try Array(offsets(b).prefix(9)), real = try ends(b)
        #expect(stored == real)
    }

    @Test func stereoPlacementChecksTheStereoLoad() throws {
        // the page checks a block's mono load and then puts in the stereo version; the app checks what goes in
        let lib = libraries[.amps]!
        let m = try #require(lib.models.filter { $0.hasMono && $0.hasStereo && !$0.isAmp }.max { $0.stereoLoad! - $0.monoLoad! < $1.stereoLoad! - $1.monoLoad! })
        var p = Preset(firmware: .amps), slot = 0
        while p.fitProblem(Preset.Block(m), at: .init(path: 0, slot: slot), lib) == nil, p.fitProblem(Preset.Block(m, stereo: true), at: .init(path: 0, slot: slot), lib) == nil {
            try p.place(Preset.Block(m, stereo: true), at: .init(path: 0, slot: slot), lib)
            slot += 1
        }
        #expect(throws: PresetError.self) { try p.place(Preset.Block(m, stereo: true), at: .init(path: 0, slot: slot), lib) }
        #expect(p.load(lib).total <= 100)
    }

    @Test func aPresetTheUnitCannotTakeIsNotBuilt() throws {
        let lib = libraries[.amps]!, base = try PresetBlob(syntheticBase())
        var p = Preset(firmware: .amps)
        #expect(throws: PresetError.self) { try p.build(on: base, lib) }                       // no blocks
        let d = lib.models.first { $0.group == .distortion && $0.hasMono }!
        try p.place(Preset.Block(d), at: .init(path: 0, slot: 0), lib)
        #expect(p.problems(lib).isEmpty)
        p[.init(path: 0, slot: 0)]!.footswitch = 1
        p.commands = [.init(source: 6, type: 15, values: Array(repeating: [0, 0, 3, 3, 0, 0, 0], count: 4))]
        #expect(throws: PresetError.self) { try p.build(on: base, lib) }                       // a switch used twice
        p.commands = []
        p.name = "A name that is far too long"
        #expect(throws: PresetError.self) { try p.build(on: base, lib) }
        p.name = "ok"
        #expect(throws: PresetError.self) {                                                    // an empty IR slot
            try p.place(Preset.Block(lib.models.first { $0.group == .ir }!), at: .init(path: 0, slot: 1), lib)
            _ = try p.build(on: base, lib)
        }
    }

    /// Stored on, the block would play only with the pedal at the heel.
    @Test func aPedalFindsTheBlockOff() throws {
        let lib = libraries[.amps]!, at = Preset.Place(path: 0, slot: 0)
        for bySnapshot in [false, true] {
            var p = Preset(firmware: .amps)
            p[at] = .init(lib.models.first { $0.group == .wah && $0.hasMono }!)
            p.setSnapshotBypass(bySnapshot, at: at)
            p.setPedal(.exp1, at: at)
            #expect(p[at]!.pedal == PedalBypass(.exp1) && p[at]!.states == [false, false, false, false])
            let back = try Preset.read(p.build(on: PresetBlob(syntheticBase()), lib), name: "", lib).preset[at]!
            #expect(back.pedal == p[at]!.pedal && back.states == p[at]!.states && back.snapshotBypass == bySnapshot)
            #expect(p[at]!.playsPushed(in: 0) == true)
            // pushed, it's on, and it's the same preset: stored as at the heel
            let atHeel = try p.build(on: PresetBlob(syntheticBase()), lib)
            var body = p, pushed = p
            pushed[at]!.pedal!.isPast = true
            body.movePedals(as: pushed)
            #expect(body[at]!.states == (bySnapshot ? [true, false, false, false] : [true, true, true, true]) && body[at]!.playsPushed(in: 0) == true)
            #expect(try body.build(on: PresetBlob(syntheticBase()), lib) == atHeel && body.withPedalsAtHeel == p)
            body.setPlaysPushed(false, at: at)
            #expect(body[at]!.states == (bySnapshot ? [false, true, true, true] : [false, false, false, false]) && body.withPedalsAtHeel[at]!.states == [true, true, true, true])
            // turned on by the person since: another pedal leaves it so
            p.toggleBlock(at: at)
            let on = p[at]!.states
            p.setPedal(.exp2, at: at)
            #expect(p[at]!.states == on && p[at]!.pedal?.source == .exp2)
            #expect(try Preset.read(p.build(on: PresetBlob(syntheticBase()), lib), name: "", lib).preset[at]!.pedal == PedalBypass(.exp2))
            p.setPedal(nil, at: at)
            #expect(p[at]!.states == on && p[at]!.pedal == nil)
        }
    }

    @Test func turningSnapshotBypassOffKeepsOneState() throws {
        let lib = libraries[.amps]!, at = Preset.Place(path: 0, slot: 0)
        var p = Preset(firmware: .amps)
        try p.place(Preset.Block(lib.models[0]), at: at, lib)
        p.selectSnapshot(2)
        p.toggleBlock(at: at)
        #expect(p[at]!.states == [true, true, false, true])
        p.setSnapshotBypass(false, at: at)
        #expect(p[at]!.states == [false, false, false, false])
    }

    @Test func negativeWholeNumbersPerSnapshot() throws {
        let lib = libraries[.amps]!, at = Preset.Place(path: 0, slot: 0), base = try PresetBlob(syntheticBase())
        var tried = 0
        for m in lib.models {
            for k in m.knobs where k.kind == .whole && k.min.double < 0 {
                var p = Preset(firmware: .amps)
                try p.place(Preset.Block(m), at: at, lib)
                p[at]!.controllers[k.id] = .snapshots([k.min, k.max, .number(0), .number(-1)])
                for s in 0..<4 {
                    p.selectSnapshot(s)
                    let back = try Preset.read(p.build(on: base, lib), name: p.name, lib).preset
                    #expect(back[at] == p[at], "\(m.id) \(k.id) snapshot \(s + 1)")
                }
                tried += 1
            }
        }
        #expect(tried > 0)
    }

    @Test func routingStaysAroundPathB() throws {
        let lib = libraries[.amps]!
        var p = Preset(firmware: .amps)
        try p.place(Preset.Block(lib.models[0]), at: .init(path: 1, slot: 3), lib)
        #expect(p.split == 4 && p.merge == 5)
        p.setRouting(split: 9, merge: 1)
        #expect(p.split == 4 && p.merge == 5)
        p.setRouting(split: 1, merge: 10)
        #expect(p.split == 1 && p.merge == 10)
    }

    @Test func changingFirmwareTakesOutWhatItLacks() throws {
        var p = Preset(firmware: .amps)
        let amps = libraries[.amps]!, amp = amps.models.first { $0.isAmp }!, dist = amps.models.first { $0.group == .distortion && $0.addedBy == nil }!
        try p.place(Preset.Block(amp), at: .init(path: 0, slot: 0), amps)
        try p.place(Preset.Block(dist), at: .init(path: 0, slot: 1), amps)
        #expect(p.adapt(to: libraries[.stock]!) == 1)
        #expect(p.blocks.map(\.model) == [dist.id] && p.firmware == .stock)
    }
}

@Suite struct TypedValueTests {
    /// Typing back what any knob shows gives what it shows, or the word for an end it was that close to: "0.0" is "Off".
    @Test func whatIsShownCanBeTyped() throws {
        var seen = 0
        for fw in Firmware.allCases {
            let knobs = libraries[fw]!.models.flatMap(\.knobs) + Preset.splitKnobs + Preset.mergeKnobs
            for k in knobs where k.kind != .toggle && !k.picksIR {
                for stereo in [false, true] {
                    let lo = k.min.double, hi = k.maximum(stereo: stereo).double
                    for f in [0, 0.004, 0.11, 0.37, 0.5, 0.63, 0.92, 1] {
                        var v = lo + (hi - lo) * f
                        if k.kind == .whole { v = v.rounded() }
                        let text = k.text(.number(v)), typed = k.value(typed: text, now: .number(v), stereo: stereo)
                        let near = abs((typed?.double ?? .infinity) - v) <= (hi - lo) * 0.005
                        #expect(typed.map(k.text) == text || (f == 0.004 && near), "\(fw) \(k.id) \(k.displayType) \(v)")
                        seen += 1
                    }
                }
            }
        }
        #expect(seen > 10_000)
    }

    @Test func percentagesPastTheUsualEnds() throws {
        let m = libraries[.stock]!.models.flatMap(\.knobs).filter { $0.displayType == "percent" }
        let both = try #require(m.first { $0.min.double == -1 }), double = try #require(m.first { $0.max.double == 2 })
        #expect(both.text(.number(-0.26)) == "-26%" && both.value(typed: "-26", now: .number(0), stereo: false)?.double == -0.26)
        #expect(double.text(.number(1.5)) == "150%" && double.value(typed: "150%", now: .number(0), stereo: true)?.double == 1.5)
    }

    @Test func waysOfTyping() throws {
        func knob(_ type: String, _ lo: Double, _ hi: Double) throws -> Knob {
            let m = libraries[.amps]!.models.flatMap(\.knobs)
            return try #require(m.first { $0.displayType == type && $0.kind == .decimal && $0.min.double == lo && $0.max.double == hi && $0.minString == nil && $0.maxString == nil })
        }
        /// To nine decimals: 35 hundredths aren't quite 0.35.
        func typed(_ k: Knob, _ s: String, now: Double) -> Double? { k.value(typed: s, now: .number(now), stereo: false).map { ($0.double * 1e9).rounded() / 1e9 } }
        let drive = try knob("knob", 0, 1), mix = try knob("percent", 0, 1)
        #expect(typed(drive, "7.5", now: 0) == 0.75 && typed(drive, " 7,5 ", now: 0) == 0.75 && typed(drive, ".5", now: 0) == 0.05)
        #expect(typed(drive, "15", now: 0) == 1 && typed(drive, "-3", now: 0.5) == 0)                       // the ends
        #expect(typed(mix, "35", now: 0) == 0.35 && typed(mix, "35 %", now: 0) == 0.35)
        for s in ["", "abc", "1.2.3", "5 dB", "nan", "inf", "0x10", "--3", "1e3"] { #expect(typed(mix, s, now: 0.5) == nil, "\(s)") }

        var hz = mix; hz.displayType = "hz"; hz.min = .number(500); hz.max = .number(20_000)
        #expect(typed(hz, "3", now: 5000) == 3000 && typed(hz, "800", now: 5000) == 800 && typed(hz, "2.5k", now: 600) == 2500)
        #expect(typed(hz, "700", now: 600) == 700 && typed(hz, "3", now: 600) == 3000 && typed(hz, "900Hz", now: 5000) == 900)
        var time = mix; time.displayType = "time"; time.min = .number(0); time.max = .number(8)
        #expect(typed(time, "350", now: 0.5) == 0.35 && typed(time, "350", now: 2) == 0.35 && typed(time, "1.5", now: 2) == 1.5 && typed(time, "2 s", now: 0.5) == 2)
        var pan = mix; pan.displayType = "pan"
        for (s, now, v) in [("30", 0.5, 0.65), ("30", 0.2, 0.35), ("+30", 0.2, 0.65), ("-30", 0.8, 0.35), ("L30", 0.8, 0.35), ("30 r", 0.2, 0.65),
                            ("Right 100", 0.2, 1), ("left 250", 0.5, 0), ("center", 0.2, 0.5), ("0", 0.2, 0.5)] {
            #expect(typed(pan, s, now: now) == v, "\(s) at \(now)")
        }
        #expect(typed(pan, "left", now: 0.5) == nil && typed(pan, "up 3", now: 0.5) == nil)
    }
}

@Suite struct KeepingTests {
    private let lib = libraries[.amps]!
    private func preset() throws -> (Preset, PresetBlob) {
        var p = Preset(firmware: .amps)
        let wah = lib.models.first { $0.group == .wah && $0.hasMono }!, delay = lib.models.first { $0.group == .delay && $0.hasMono }!
        let loop = lib.models.first { $0.blockType == FirmwareModel.loopType }!
        try p.place(.init(wah), at: .init(path: 0, slot: 0), lib)
        try p.place(.init(delay), at: .init(path: 0, slot: 1), lib)
        try p.place(.init(loop), at: .init(path: 1, slot: 4), lib)
        p[.init(path: 0, slot: 0)]!.pedal = PedalBypass(.exp1)
        p[.init(path: 0, slot: 1)]!.footswitch = 2
        p[.init(path: 1, slot: 4)]!.footswitch = 2
        p[.init(path: 1, slot: 4)]!.values[Knob.trailsID] = .bool(true)
        p.switches[1] = SwitchLook(label: "Wet", colour: 4, momentary: true)
        return (p, try p.build(on: PresetBlob(syntheticBase()), lib))
    }

    @Test func readsAndFilesThemAll() throws {
        let (p, blob) = try preset(), o = try Preset.read(blob, name: p.name, lib)
        var back = o.preset
        #expect(back.base == blob && o.notKept == [])
        #expect(try Preset.open(back.fileData()) { libraries[$0]! }.preset == back)
        #expect(try back.unitBytes(orOn: PresetBlob(syntheticBase()), lib) == blob)
        back.base = nil
        #expect(back == p)
        // the pedal's entry as the unit has it (docs/hxedit-preset-format.md; 16 of Line 6's presets)
        let e = try blob.body()[4]?[1]?[0]?[1]
        #expect(e == .dict([0: .int(1), 1: .int(0), 2: .null, 3: .null, 4: .int(2), 5: .int(1), 9: .int(5), 10: .int(300), 11: .bool(false)]))
    }

    /// A label the unit gave, unlike the app's, stays on what still has its switch.
    @Test func keepsTheUnitsLabels() throws {
        var (_, blob) = try preset()
        try blob.replace([3, 8, 1, 0, 11, 5], with: .cString("Unit's own"))
        try blob.replace([3, 8, 1, 0, 10], with: .int(1))
        func entry(_ b: PresetBlob, _ i: Int = 1) throws -> MPValue? { try b.body()[3]?[8]?[i] }
        var p = try Preset.read(blob, name: "", lib).preset
        let loop = Preset.Place(path: 1, slot: 4), other = try PresetBlob(syntheticBase())
        p.toggleBlock(at: .init(path: 0, slot: 0))
        #expect(try entry(p.unitBytes(orOn: other, lib)) == entry(blob))
        p.toggleBlock(at: loop)
        let off = try entry(p.unitBytes(orOn: other, lib))?[0]
        #expect(off?[11]?[7] == .bool(false) && off?[11]?[5]?.text == "Unit's own" && off?[10] == .int(1) && off?[14]?.text == "Wet")
        try p.move(loop, to: .init(path: 1, slot: 6))
        let moved = try entry(p.unitBytes(orOn: other, lib))?[0]
        #expect(moved?[11]?[8] == .int(18) && moved?[11]?[5]?.text == "Unit's own" && moved?[14]?.text == "Wet")
        p[.init(path: 1, slot: 6)]!.footswitch = nil
        p.clearUnusedSwitches()
        #expect(p.switches[1].label == "Wet")                   // the delay still has it
        p.remove(at: .init(path: 0, slot: 1))
        p.clearUnusedSwitches()
        #expect(p.switches[1] == SwitchLook())
    }

    @Test func footswitches() throws {
        var (p, _) = try preset()
        let wah = Preset.Place(path: 0, slot: 0), delay = Preset.Place(path: 0, slot: 1), m = lib[p[delay]!.model]!
        let mix = m.knobs.first { $0.id == "Mix" }!, toggle = m.knobs.first { $0.kind == .toggle }
        p.setSwitch(3, of: mix, at: delay, lib)
        if let toggle { p.setSwitch(3, of: toggle, at: delay, lib) }
        p[wah]!.footswitch = 3
        p.switches[2] = SwitchLook(label: "Solo", colour: 6, momentary: true)
        #expect(p.uses(ofSwitch: 3, lib).count == (toggle == nil ? 2 : 3) && p.uses(ofSwitch: 3, lib).first == SwitchUse(place: wah))
        #expect(p.uses(ofSwitch: 2, lib).count == 2 && p.uses(ofSwitch: 1, lib).isEmpty)

        // at the value it was read with, whichever of the two it is
        p[delay]!.values["Mix"] = mix.maximum(stereo: false)
        p.turn(.number(0.8), of: mix, at: delay, lib)
        #expect(p[delay]!.controllers["Mix"] == .range(.fs3, min: mix.default, max: .number(0.8), cc: nil) && p[delay]!.value(mix) == .number(0.8))
        p.setSwitchValue(.number(0.125), pressed: false, of: mix, at: delay)
        #expect(p[delay]!.controllers["Mix"] == .range(.fs3, min: .number(0.125), max: .number(0.8), cc: nil) && p[delay]!.value(mix) == .number(0.8))
        p.setSwitch(4, of: mix, at: delay, lib)                 // to another switch, with its two values
        #expect(p[delay]!.controllers["Mix"] == .range(.fs4, min: .number(0.125), max: .number(0.8), cc: nil))
        p.setSwitch(3, of: mix, at: delay, lib)
        p.setSwitchValue(.number(0.75), pressed: true, of: mix, at: delay)

        // there and back in the unit's form
        let blob = try p.build(on: PresetBlob(syntheticBase()), lib), entries = try blob.body()[3]?[8]?[2]?.array ?? []
        #expect(entries.count == p.uses(ofSwitch: 3, lib).count && Set(entries.compactMap { $0[10]?.int }).count == entries.count)
        #expect(entries.allSatisfy { $0[12] == .bool(true) && $0[14]?.text == "Solo" && $0[15] == .bool(true) && $0[16] == .int(6) })
        var back = try Preset.read(blob, name: p.name, lib).preset
        back.base = nil
        #expect(back == p)
        for u in p.uses(ofSwitch: 3, lib) { p.remove(u) }
        p.clearUnusedSwitches()
        #expect(!p.usesSwitch(3) && p.switches[2] == SwitchLook())
        #expect(SwitchLook.colours.count == 12 && SwitchLook.colours[2] == "Red" && SwitchLook.colours[6] == "Green")
    }

    /// Commands whose settings are in section 2 alone, as some of Line 6's presets have them.
    @Test func keepsCommandsNobodyChanged() throws {
        var (p, _) = try preset()
        p.commands = [.init(source: 0, type: 5, values: Array(repeating: [0, 0, 0, 0, 0, 0, 0], count: 4))]
        var blob = try p.build(on: PresetBlob(syntheticBase()), lib)
        try blob.set([2, 1, 0, 2], to: 53)
        var q = try Preset.read(blob, name: "", lib).preset
        q.toggleBlock(at: .init(path: 0, slot: 0))
        #expect(try q.unitBytes(orOn: blob, lib).body()[2] == blob.body()[2])
        q.commands[0].type = 4
        #expect(try q.unitBytes(orOn: blob, lib).body()[2]?[0]?[0] == .int(4))
    }

    /// The unit plays a snapshot that isn't marked as used with the current one's blocks.
    @Test func unmarkedSnapshotsPlayTheCurrentBlocks() throws {
        var (p, _) = try preset()
        let at = Preset.Place(path: 0, slot: 1)
        p[at]!.states = [false, true, true, true]
        var blob = try p.build(on: PresetBlob(syntheticBase()), lib)
        #expect(try Preset.read(blob, name: "", lib).preset[at]!.states == [false, true, true, true])
        try blob.set([10, 10, 2, 0], to: false)
        #expect(try Preset.read(blob, name: "", lib).preset[at]!.states == [false, true, false, true])
    }
}

@Suite struct LiveChangeTests {
    private let lib = libraries[.amps]!

    /// Sending a split and merge at 0, as the preset the unit plays has them, crashed one.
    @Test func neverSendsAPresetWithoutPlacesForTheSplit() throws {
        var blob = try PresetBlob(syntheticBase())
        try blob.set([0, 22, 11, 20, 15, 13], to: 0)
        try blob.set([0, 22, 21, 20, 17, 13], to: 0)
        let p = try Preset.read(running: blob, name: "", lib).preset
        #expect(p.split == 1 && p.merge == 10)
        #expect(try p.unitBytes(orOn: blob, lib) == PresetBlob(syntheticBase()))
    }

    /// Between any two presets: what goes over by itself, put into the one playing, leaves only what the whole preset has to be sent for.
    @Test func whatGoesLiveAndWhatDoesnt() throws {
        var r = Seeded(11), live = 0
        for _ in 0..<150 {
            let a = randomPreset(lib, &r)
            var b = a
            b.name = "Other"
            var values = 0, toggles = 0
            for p in b.places {
                guard let block = b[p], let m = lib[block.model], !lib.isShortLooper(block) else { continue }
                if r.chance(0.5) { b.toggleBlock(at: p); toggles += 1 }
                guard let k = m.knobs.filter({ !$0.picksIR && lib.parameterIndex($0, of: block) != nil }).randomElement(using: &r) else { continue }
                let v = randomValue(k, stereo: block.stereo, &r)
                if Float(v.double) == Float(block.value(k).double) { continue }
                b[p]!.values[k.id] = v
                if case .snapshots(var all)? = b[p]!.controllers[k.id] { all[b.snapshot] = v; b[p]!.controllers[k.id] = .snapshots(all) }
                values += 1
            }
            var playing = a
            let d = b.differences(from: &playing, lib)
            try #require(d.rest == nil && d.live.count == values + toggles, "\(d)")
            live += d.live.count
            playing.name = b.name
            try #require(playing == b)
            #expect(b.differences(from: &playing, lib).isEmpty)
        }
        #expect(live > 200)
    }

    /// NAM's capture changes while it plays.
    @Test func anotherCaptureGoesLive() throws {
        let nam = lib.models.first { $0.name == "NAM A2 Lite" }!, at = Preset.Place(path: 0, slot: 2), k = nam.knobs.first { $0.picksIR }!
        var a = Preset(firmware: .amps)
        try a.place(.init(nam), at: at, lib)
        var b = a, playing = a
        b.setValue(.number(7), of: k, at: at, lib)
        let d = b.differences(from: &playing, lib), i = try #require(lib.parameterIndex(k, of: b[at]!))
        #expect(d.rest == nil && d.live == [.knob(position: at.position, knob: i, value: .int(7))] && playing == b)
    }

    /// Waiting changes of the same thing become one, but each stays in the snapshot it was made in.
    @Test func waitingChanges() {
        var w: [LiveChange] = []
        func add(_ c: LiveChange...) { for c in c { LiveChange.add(c, to: &w) } }
        add(.on(position: 1, true), .knob(position: 1, knob: 0, value: .int(1)), .on(position: 1, false))
        #expect(w == [.on(position: 1, false), .knob(position: 1, knob: 0, value: .int(1))])
        add(.snapshot(1), .snapshot(2), .on(position: 1, true), .on(position: 1, false), .on(position: 1, true))
        #expect(w.suffix(2) == [.snapshot(2), .on(position: 1, true)] && w.count == 4)
        add(.snapshot(0), .knob(position: 1, knob: 0, value: .int(3)))
        #expect(w.count == 6 && w[1] == .knob(position: 1, knob: 0, value: .int(1)))
    }

    /// The output's level and pan: to the unit's bytes and back, in the app's files and in HX Edit's.
    @Test func theOutput() throws {
        let base = try PresetBlob(syntheticBase())
        let eq = Preset.Block(lib.models.first { $0.group == .eq && $0.hasMono }!)
        var p = try Preset.read(base, name: "Made up", lib).preset, other = Preset(firmware: .amps)
        try p.place(eq, at: .init(path: 0, slot: 0), lib); try other.place(eq, at: .init(path: 0, slot: 0), lib)
        #expect(p.outputValues == ["pan": .number(0.5), "gain": .number(0)])
        #expect(try p.build(on: base, lib).body()[0]?[22]?[10] == base.body()[0]?[22]?[10])
        p.outputValues = ["pan": .number(0.25), "gain": .number(-4.5)]
        let sent = try p.build(on: base, lib)
        #expect(try sent.body()[0]?[22]?[10]?[20]?[7]?[4] == .array([.float(0.25), .float(-4.5)]))
        #expect(try Preset.read(sent, name: "", lib).preset.outputValues == p.outputValues)
        // another preset's bytes underneath don't leave their level
        #expect(try other.build(on: sent, lib).body()[0]?[22]?[10] == base.body()[0]?[22]?[10])
        #expect(try Preset.open(p.fileData()) { _ in lib }.preset.outputValues == p.outputValues)
        // a file from before, with the preset it was read from
        p.base = sent
        var old = try #require(JSONSerialization.jsonObject(with: p.fileData()) as? [String: Any]), state = old["state"] as! [String: Any]
        state["output"] = nil; old["state"] = state
        #expect(try Preset.open(JSONSerialization.data(withJSONObject: old)) { _ in lib }.preset.outputValues == p.outputValues)
        let back = try Preset.open(helix: p.helixFile(lib).data, lib)
        #expect(back.preset.outputValues == p.outputValues && back.notKept.isEmpty)
    }

    @Test func whatTakesTheWholePreset() throws {
        var a = Preset(firmware: .amps)
        let at = Preset.Place(path: 0, slot: 2), delay = lib.models.first { $0.group == .delay && $0.hasMono && $0.hasStereo }!, k = delay.knobs.first { $0.kind == .decimal }!
        try a.place(.init(delay), at: at, lib)
        try a.place(.init(lib.models.first { $0.blockType == FirmwareModel.irType }!), at: .init(path: 0, slot: 5), lib)
        let ir = lib[a[.init(path: 0, slot: 5)]!.model]!.knobs.first { $0.picksIR }!
        func why(_ change: (inout Preset) throws -> Void) rethrows -> String? {
            var b = a, playing = a
            try change(&b)
            return b.differences(from: &playing, lib).rest
        }
        #expect(try why { try $0.move(at, to: .init(path: 0, slot: 3)) } == "the blocks")
        #expect(try why { try $0.setStereo(true, at: at, lib) } == "the blocks")
        #expect(why { $0[at]!.footswitch = 1 }?.contains("on and off") == true)
        #expect(why { $0[at]!.pedal = PedalBypass(.exp1) }?.contains("on and off") == true)
        #expect(why { $0.setController(.exp1, of: k, at: at, lib) }?.contains("knobs") == true)
        #expect(why { $0.setRouting(merge: 4) } == nil)         // nothing is on path B
        #expect(why { $0[.init(path: 1, slot: 3)] = a[at]; $0.setRouting(merge: 4) } == "the blocks")
        #expect(why { $0.mergeValues["Level"] = .number(-3) } == "the split and merge")
        #expect(why { $0.outputValues["gain"] = .number(-3) } == "the output")
        #expect(why { $0.switches[0].label = "X" } == "footswitch labels")
        #expect(why { $0.name = "X" } == nil)
        // and what doesn't
        func live(_ change: (inout Preset) -> Void) -> [LiveChange] {
            var b = a, playing = a
            change(&b)
            let d = b.differences(from: &playing, lib)
            return d.rest == nil && b.differences(from: &playing, lib).isEmpty ? d.live : []
        }
        #expect(live { $0.selectSnapshot(1) } == [.snapshot(1)])
        #expect(live { $0.snapshotNames[0] = "X"; $0.snapshotNames[1] = "" } == [.snapshotName(0, "X")])
        #expect(live { $0.setValue(.number(7), of: ir, at: .init(path: 0, slot: 5), lib) } == [.knob(position: 6, knob: 0, value: .int(7))])
    }
}

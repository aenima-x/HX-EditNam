import Foundation
import Testing
@testable import HXCore
@testable import MadeUpUnit

@Suite struct CommandCenterTests {
    /// Every kind of command, its settings, ranges and defaults, and the examples, against the page's.
    @Test func sameAsThePage() throws {
        let page = try WebPage(.amps)
        let theirs = try page.run("""
        JSON.stringify({ kinds: Object.entries(CC_TYPES).map(([id, t]) => [+id, t.src, !!t.checked, ccDefaults(+id), t.sets.map(k => typeof CC_SET[k][2][0] === "string" ? [0, CC_SET[k][2].length - 1] : CC_SET[k][2])]),
          labels: [HOTKEYS, LOOPER_FN, CC_SET.snapP[2], CC_SET.mmc[2], CC_SET.mod[2], CC_SET.wait[2], CC_SET.amp[2], CC_SET.ch[2]].map(x => x.length),
          names: CC_SOURCES, examples: CC_EXAMPLES.map(e => Object.entries(e.cmds).map(([s, c]) => [+s, c.type, ...ccFix(c.type, c.v)])) })
        """)!
        let t = try JSONDecoder().decode(JSON.self, from: Data(theirs.utf8))
        func ints(_ j: JSON?) -> [Int] { if case .array(let a)? = j { a.compactMap(\.int) } else { [] } }
        func list(_ j: JSON?) -> [JSON] { if case .array(let a)? = j { a } else { [] } }
        #expect(Preset.Command.sources.map(Preset.Command.sourceName) == list(t["names"]).compactMap(\.text))
        let kinds = list(t["kinds"])
        #expect(kinds.count == CommandKind.all.count - 1)       // Ext Amp for Instant: the page leaves it out
        for k in kinds {
            let f = list(k), kind = try #require(CommandKind[f[0].int!]), first = kind.source == .instant ? 0 : kind.source == .footswitch ? 6 : 12
            #expect(["instant": .instant, "fs": .footswitch, "exp": .pedal][f[1].text!] == kind.source && f[2].bool == kind.isChecked)
            #expect(Preset.Command(source: first, kind: kind).values == Array(repeating: ints(f[3]), count: 4), "\(kind.name)")
            #expect(kind.settings.map { [$0.range.lowerBound, $0.range.upperBound] } == list(f[4]).map { ints($0) }, "\(kind.name)")
        }
        var p = Preset(firmware: .amps)
        for (e, page) in zip(CommandExample.all, list(t["examples"])) {
            p.commands = []
            try p.add(e)
            #expect(p.commands.map { [$0.source, $0.type] + $0.values[2] } == list(page).map { ints($0) }, "\(e.name)")
        }
        #expect(CommandExample.all.count == list(t["examples"]).count)
        #expect(CommandKind[12]!.settings[3].text(19) == "S" && CommandKind[5]!.settings[1].text(48) == "C3")
    }

    @Test func aCommandHasItsSwitchToItself() throws {
        let lib = libraries[.amps]!, at = Preset.Place(path: 0, slot: 0), m = lib.models.first { $0.group == .delay && $0.hasMono }!
        var p = Preset(firmware: .amps)
        try p.place(.init(m), at: at, lib)
        p[at]!.footswitch = 2
        p.setController(.fs2, of: m.knobs.first { $0.kind == .decimal }!, at: at, lib)
        p.switches[1].label = "Echo"
        #expect(p.switchUses(2) == 2 && p.problems(lib).isEmpty)
        try p.setCommand(CommandKind[15], on: 7)
        #expect(p.switchUses(2) == 0 && p[at]!.controllers.isEmpty && p.switches[1] == SwitchLook() && p.problems(lib).isEmpty)
        // settings belong to a snapshot, and stay in range
        p.selectSnapshot(2)
        p.setCommandSetting(1, to: 99, on: 7)
        #expect(p.command(on: 7)!.values.map { $0[2] } == [3, 3, 6, 3] && p.command(on: 7)!.pressesInVain(in: 2))
        p.copyCommandsToAllSnapshots()
        #expect(p.command(on: 7)!.values.map { $0[2] } == [6, 6, 6, 6])
        try p.setCommand(nil, on: 7)
        #expect(p.commands.isEmpty)
        for s in 0..<12 { try p.setCommand(CommandKind.all.first { $0.source == Preset.Command.sourceKind(s) }, on: s) }
        #expect(throws: PresetError.self) { try p.setCommand(CommandKind[3], on: 12) }
        // the unit's form and back
        let blob = try PresetBlob(syntheticBase()), back = try Preset.read(p.unitBytes(orOn: blob, lib), name: "", lib).preset
        #expect(back.commands == p.commands)
    }
}

@Suite struct HelixFileTests {
    /// What .hlx files can hold comes back the same.
    @Test(arguments: [Firmware.stock, .amps]) func thereAndBack(_ fw: Firmware) throws {
        let lib = libraries[fw]!
        var r = Seeded(5), blocks = 0
        for n in 0..<120 {
            var p = randomPreset(lib, &r)
            p.commands = []
            for place in p.places {
                guard var b = p[place] else { continue }
                if lib[b.model]!.takesOver { p.remove(at: place); continue }
                b.midiCC = nil
                b.controllers = b.controllers.filter { if case .range(.midi, _, _, _) = $0.value { false } else { true } }
                // Trails and Mic aren't firmware knobs with a range of their own to keep to
                if b.footswitch == nil, r.chance(0.2) { b.pedal = PedalBypass(r.pick([.exp1, .exp2])) }
                p[place] = b
            }
            if r.chance(0.5), let kind = CommandKind.all.filter({ $0.source == .instant && $0.settings.allSatisfy { $0.key != nil } }).randomElement(using: &r) { try p.setCommand(kind, on: 2) }
            if r.chance(0.5), let kind = CommandKind.all.filter({ $0.source == .footswitch }).randomElement(using: &r) { try p.setCommand(kind, on: 9) }
            for c in p.commands { for (i, s) in c.kind!.settings.enumerated() { p.setCommandSetting(i, to: Int.random(in: s.range, using: &r), on: c.source) } }
            for i in p.switches.indices where p.usesSwitch(i + 1) && r.chance(0.3) { p.switches[i] = SwitchLook(label: "L\(i)", colour: i + 1) }
            if p.rows[1].allSatisfy({ $0 == nil }) { p.split = 1; p.merge = 10 }
            let (data, leftOut) = try p.helixFile(lib)
            #expect(leftOut == [])
            let o = try Preset.open(helix: data, lib)
            #expect(o.notKept == [] && o.movedBlocks == 0 && o.skippedBlocks == 0)
            for place in p.places where p[place] != o.preset[place] { 
                let a = p[place]!, b = o.preset[place]
                let values = a.values.filter { b?.values[$0.key] != $0.value }.map { "\($0.key) \($0.value) \(String(describing: b?.values[$0.key]))" }
                Issue.record("preset \(n) \(a.model) \(String(describing: b?.model)) \(a.stereo) \(values) \(a.states == b?.states) \(a.controllers) \(String(describing: b?.controllers)) \(String(describing: a.pedal)) \(String(describing: b?.pedal))")
                return
            }
            try #require(p == o.preset, "preset \(n)")
            blocks += p.blocks.count
        }
        #expect(blocks > 200)
    }

    @Test func tellsWhatItLeavesOut() throws {
        let lib = libraries[.amps]!, nam = lib.models.first { $0.name == "NAM A2 Lite" }!, delay = lib.models.first { $0.group == .delay && $0.hasMono }!
        var p = Preset(firmware: .amps)
        try p.place(.init(nam), at: .init(path: 0, slot: 0), lib)
        try p.place(.init(delay), at: .init(path: 0, slot: 1), lib)
        p[.init(path: 0, slot: 1)]!.midiCC = 4
        let (data, leftOut) = try p.helixFile(lib)
        #expect(leftOut.count == 2 && leftOut[0].contains("NAM A2 Lite"))
        let o = try Preset.open(helix: data, lib)
        #expect(o.preset.blocks.map(\.model) == [delay.id])
        // the model NAM took the place of isn't NAM
        let regal = #"{"schema":"L6Preset","version":6,"data":{"device":2162693,"meta":{"name":"A name far too long for it"},"tone":{"dsp0":{"block0":{"@model":"HD2_DistRegalBassDI","@position":0,"@path":0,"@enabled":true,"Drive":0.5}}}}}"#
        let r = try Preset.open(helix: Data(regal.utf8), lib)
        #expect(r.preset.blocks.isEmpty && r.notKept.first?.contains("Regal Bass DI") == true && r.preset.name == "A name far too l")
        #expect(try Preset.open(helix: Data(regal.utf8), libraries[.stock]!).preset.blocks.count == 1)
        for bad in ["", "{}", "[1]", #"{"data":{"tone":3}}"#] { #expect(throws: PresetError.self) { try Preset.open(helix: Data(bad.utf8), lib) } }
    }

    /// HX_HLX: a folder of .hlx files saved by HX Edit. Those of an HX Effects, opened and written again, say the same.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HX_HLX"] != nil)) func realFiles() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["HX_HLX"]!), lib = libraries[.stock]!, amps = libraries[.amps]!
        var opened = 0, own = 0, same = 0, notes: [String: Int] = [:], unlike: [String: Int] = [:], built = 0
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! where url.pathExtension == "hlx" {
            guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(JSON.self, from: data), let tone = file["data"]?["tone"], tone["dsp0"] != nil else { continue }
            let isOwn = file["data"]?["device"]?.int == 2162693
            let o = try Preset.open(helix: data, isOwn ? lib : amps)
            opened += 1
            if (o.preset.problems(amps).filter { !$0.contains("DSP") && !$0.contains("at most") && !$0.contains("at least") }).isEmpty { built += 1 }
            if isOwn { own += 1; for n in o.notKept { notes["own: " + n.replacing(#/[\d.]+/#, with: "N"), default: 0] += 1 } }
            guard isOwn, o.movedBlocks == 0 else { continue }
            let again = try JSONDecoder().decode(JSON.self, from: o.preset.helixFile(lib).data)["data"]!["tone"]!
            // by place, as the numbers of the blocks are only their order
            func keys(_ t: JSON) -> [String: String] {
                Dictionary(t["dsp0"]!.object.filter { $0.key.hasPrefix("block") }.map { ("\($0.value["@path"]?.int ?? 0) \($0.value["@position"]!.int!)", $0.key) }, uniquingKeysWith: { a, _ in a })
            }
            let a = keys(tone), b = keys(again)
            var differs = false
            func compare(_ x: JSON?, _ y: JSON?, _ what: String, _ skip: Set<String> = []) {
                for (k, v) in x?.object ?? [:] where !skip.contains(k) {
                    let w = y?[k]
                    if case .object = v { compare(v, w, what + "/<>", skip); continue }
                    if let m = v.double, let n = w?.double, abs(m - n) <= 1e-5 * max(1, abs(m)) { continue }
                    if v != w { differs = true; unlike["\(what)/\(k.hasPrefix("@") && w != nil ? k : "\(x?["@model"]?.text ?? "") \(k)"): \(w == nil ? "missing" : "\(v) \(w!)")", default: 0] += 1 }
                }
            }
            for (at, k) in a where b[at] != nil {
                compare(tone["dsp0"]![k], again["dsp0"]![b[at]!], "block", ["@uuid"])
                compare(tone["controller"]?["dsp0"]?[k], again["controller"]?["dsp0"]?[b[at]!], "controller", ["@snapshot_disable", "@fs_primary", "@fs_label", "@fs_ledcolor", "@fs_enabled"])
                compare(tone["footswitch"]?["dsp0"]?[k], again["footswitch"]?["dsp0"]?[b[at]!], "footswitch", ["@fs_primary", "@fs_label", "@fs_ledcolor", "@fs_enabled"])
                for s in 0..<4 where tone["snapshot\(s)"]?["@valid"]?.bool == true && tone["dsp0"]![k]!["@no_snapshot_bypass"]?.bool != true {
                    compare(.object(["on": tone["snapshot\(s)"]!["blocks"]?["dsp0"]?[k] ?? .null]), .object(["on": again["snapshot\(s)"]!["blocks"]?["dsp0"]?[b[at]!] ?? .null]), "snapshot \(s == tone["global"]?["@current_snapshot"]?.int ? "shown" : "other")")
                    compare(.object((tone["snapshot\(s)"]!["controllers"]?["dsp0"]?[k]?.object ?? [:]).filter { tone["controller"]?["dsp0"]?[k]?[$0.key]?["@controller"]?.int == 10 }), again["snapshot\(s)"]!["controllers"]?["dsp0"]?[b[at]!], "values", ["@fs_enabled"])
                }
            }
            for (k, v) in tone.object where k.hasPrefix("command") {
                compare(v, again[k], "command", ["@fs_label", "@current", "@pending", "@fs_primary"])
                for s in 0..<4 where tone["snapshot\(s)"]?["@valid"]?.bool == true { compare(tone["snapshot\(s)"]?["commands"]?[k], again["snapshot\(s)"]?["commands"]?[k], "command values", ["@current", "@pending", "@fs_enabled"]) }
            }
            compare(tone["dsp0"]!["split"], again["dsp0"]!["split"], "split"); compare(tone["dsp0"]!["join"], again["dsp0"]!["join"], "join")
            if !differs { same += 1 }
        }
        print("hlx: \(opened) opened, \(built) without problems of ours; \(own) of an HX Effects, \(same) the same when written again")
        for (n, c) in notes.sorted(by: { $0.value > $1.value }) { print("hlx note \(c): \(n)") }
        for (n, c) in unlike.sorted(by: { $0.value > $1.value }).prefix(40) { print("hlx differs \(c): \(n)") }
        #expect(opened > 0)
    }
}

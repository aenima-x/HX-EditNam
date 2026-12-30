import Foundation
@testable import MadeUpUnit
import Testing
@testable import HXCore

/// The app against the web page's own code: same models, same bytes, same reading, same rules.
@Suite struct PageComparisonTests {
    @Test(arguments: Firmware.allCases, [true, false])
    func models(_ fw: Firmware, _ builds: Bool) throws {
        let page = try WebPage(fw, realNames: builds, lowerCharges: builds)
        let lib = ModelLibrary(catalog, firmware: fw, realNames: builds, lowerCharges: builds)
        // every field the page has, a line a knob
        let theirs = try page.run("""
        const v = x => typeof x === "boolean" ? String(x) : x == null ? "-" : String(new Uint32Array(Float32Array.of(x).buffer)[0]), t = x => x ?? "-";
        MODELS.map(m => [m.id, m.name, t(m.line6Name), m.group, t(m.fwNames.mono), t(m.fwNames.stereo), m.btype, m.legacy, t(m.fw && m.fw.build),
          m.load == null ? "-" : m.load.toFixed(6), m.loadStereo == null ? "-" : m.loadStereo.toFixed(6), m.amp].join("|") + "\\n" +
          m.params.map(p => [p.symbolicID, p.name, p.valueType, p.displayType || "", t(p.slot), v(p.min), v(p.max), v(p.default), v(p.default_stereo), v(p.max_stereo),
            !!p["stereo-only"], t(p.minString), t(p.maxString), t(p.midString),
            Object.entries(p.labels || {}).map(([k, l]) => [+k, l]).sort((a, b) => a[0] - b[0]).map(x => x.join("=")).join(";")].join("|")).join("\\n")).join("\\n")
        """)!.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func num(_ x: KnobValue?) -> String {
            switch x {
            case nil: return "-"
            case .bool(let b)?: return String(b)
            case .number(let d)?: return String(Float(d).bitPattern)
            }
        }
        let ours = lib.models.flatMap { m -> [String] in
            let head: [String] = [m.id, m.name, m.line6Name ?? "-", m.group.rawValue, m.monoName ?? "-", m.stereoName ?? "-", "\(m.blockType)", "\(m.legacy)",
                                  m.addedBy?.rawValue ?? "-", m.monoLoad?.fixed(6) ?? "-", m.stereoLoad?.fixed(6) ?? "-", "\(m.isAmp)"]
            return [head.joined(separator: "|")] + (m.knobs.isEmpty ? [""] : m.knobs.map { k in
                let f: [String] = [k.id, k.name, k.kind == .toggle ? "2" : k.kind == .whole ? "0" : "1", k.displayType, k.slot.map(String.init) ?? "-",
                                   num(k.min), num(k.max), num(k.default), num(k.stereoDefault), num(k.stereoMax), "\(k.stereoOnly)",
                                   k.minString ?? "-", k.maxString ?? "-", k.midString ?? "-",
                                   k.labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")]
                return f.joined(separator: "|")
            })
        }
        #expect(ours.count == theirs.count)
        #expect(lib.models.count > 200)
        for (a, b) in zip(ours, theirs) where a != b { Issue.record("\(fw): app  \(a)\n page \(b)"); break }
    }

    // in parts, which run side by side: each has a page of its own
    @Test(arguments: Firmware.allCases, 1...4 as ClosedRange<UInt64>)
    func buildsTheSameBytesAndReadsThemBack(_ fw: Firmware, _ seed: UInt64) throws {
        let page = try WebPage(fw), lib = libraries[fw]!, base = syntheticBase()
        let irs = String(decoding: try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: irMD5s.map { (String($0), $1) })), as: UTF8.self)
        var r = Seeded(seed), previous = base
        for n in 0..<15 {
            let p = randomPreset(lib, &r), file = String(decoding: try p.fileData(), as: UTF8.self)
            // on an empty base, and on the last preset made, whose blocks and controllers have to be cleared
            for on in [base, previous] {
                let ours = try p.build(on: PresetBlob(on), lib, irMD5s: irMD5s).bytes
                do {
                    let theirs = try page.call("buildHex", file, on.hex, irs)
                    try #require(ours.hex == theirs, "preset \(n) (\(fw))")
                } catch let e as PresetError where e.description.contains("in place") {
                    // the page can't build a negative whole number set per snapshot; what it reads back is checked below
                    let negative = p.spec(lib).snapshotKnobs.contains { k in k.values[p.snapshot].double < 0 }
                    try #require(negative, "\(e)")
                }
                if on == base { previous = ours }
            }

            let back = try Preset.read(PresetBlob(previous), name: p.name, lib)
            #expect(back.unknownBlocks == 0 && back.skippedBlocks == 0 && back.movedBlocks == 0)
            var text = String(decoding: try back.preset.fileData(), as: UTF8.self)
            text = try page.call("canonFile", text)
            let pageReads = try page.call("readHex", previous.hex, p.name)
            try #require(text == pageReads, "reading preset \(n) (\(fw))")
            // and what was read builds the same preset again
            let again = try back.preset.build(on: PresetBlob(base), lib, irMD5s: irMD5s).bytes, first = try p.build(on: PresetBlob(base), lib, irMD5s: irMD5s).bytes
            try #require(again == first, "rebuilding preset \(n) (\(fw))")
        }
    }

    @Test(arguments: 0..<8)
    func everyModelBuildsTheSameBytes(_ part: Int) throws {
        let page = try WebPage(.full), lib = libraries[.full]!, base = syntheticBase()
        let irs = String(decoding: try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: irMD5s.map { (String($0), $1) })), as: UTF8.self)
        for (i, m) in lib.models.enumerated() where i % 8 == part {
            for stereo in [false, true] where stereo ? m.hasStereo : m.hasMono {
                var p = Preset(firmware: .full)
                try p.place(Preset.Block(m, stereo: stereo), at: .init(path: stereo ? 1 : 0, slot: 4), lib)
                let ours = try p.build(on: PresetBlob(base), lib, irMD5s: irMD5s).bytes
                let theirs = try page.call("buildHex", String(decoding: p.fileData(), as: UTF8.self), base.hex, irs)
                try #require(ours.hex == theirs, "\(m.id)")
            }
        }
    }

    @Test(arguments: 1...5 as ClosedRange<UInt64>)
    func editingFollowsTheSameRules(_ seed: UInt64) throws {
        let page = try WebPage(.full), lib = libraries[.full]!
        var r = Seeded(seed), refused = 0
        for _ in 0..<5 {
            var p = Preset(firmware: .full)
            try page.run("emptyEditor(); state.snaps.cur = 0; state.name = 'New Preset'")
            for step in 0..<40 {
                let at = r.pick(p.places), key = "{row: \(at.path), slot: \(at.slot)}", b = p[at]
                var what = "", ourError: String?
                try page.run("said = null; state.sel = \(key)")
                switch Int.random(in: 0..<7, using: &r) {
                case 0, 1:
                    let m = r.pick(lib.models)
                    what = "place \(m.id)"
                    do { try p.place(Preset.Block(m), at: at, lib) } catch let e as PresetError { ourError = e.description }
                    try page.run("ui.channel = 'all'; placeModel(byId['\(m.id)'])")
                case 2 where b != nil:
                    what = "remove"; p.remove(at: at)
                    try page.run("removeSelected()")
                case 3 where b != nil:
                    let to = r.pick(p.places)
                    what = "move to \(to)"
                    do { try p.move(at, to: to) } catch let e as PresetError { ourError = e.description }
                    try page.run("moveBlock(\(at.path), \(at.slot), \(to.path), \(to.slot))")
                case 4 where b != nil:
                    let m = lib[b!.model]!, stereo = !b!.stereo
                    guard m.hasMono && m.hasStereo else { continue }
                    what = "stereo \(stereo)"
                    do { try p.setStereo(stereo, at: at, lib) } catch let e as PresetError { ourError = e.description }
                    try page.run("setStereo(state.rows[\(at.path)][\(at.slot)], \(stereo))")
                case 5 where b != nil:
                    if r.chance(0.3) {
                        what = "toggle"; p.toggleBlock(at: at)
                        try page.run("toggleOn(state.rows[\(at.path)][\(at.slot)])")
                    } else if let k = lib[b!.model]!.knobs.randomElement(using: &r) {
                        let v = randomValue(k, stereo: b!.stereo, &r)
                        what = "\(b!.model) \(k.id) = \(v)"
                        let split = p.setValue(v, of: k, at: at, lib)
                        _ = try page.call("((r, s, id, v) => putValue(state.rows[r][s], id, v))", at.path, at.slot, k.id, { switch v { case .bool(let b): b as Any; case .number(let d): d as Any } }())
                        let pageSplit = try page.run("said !== null") == "true"
                        #expect(split == pageSplit)
                        try page.run("said = null")
                    }
                case 6:
                    let k = Int.random(in: 0..<4, using: &r)
                    what = "snapshot \(k)"; p.selectSnapshot(k)
                    try page.run("setSnapshot(\(k))")
                default: continue
                }
                if ourError != nil { refused += 1 }
                let said = try page.run("said")
                try #require(ourError == said, "step \(step): \(what)")
                let ours = try page.call("canonFile", String(decoding: p.fileData(), as: UTF8.self))
                let theirs = try page.run("canon(state)")
                try #require(ours == theirs, "step \(step): \(what)")
            }
        }
        #expect(refused > 0)
    }

    @Test func showsTheSameValues() throws {
        let page = try WebPage(.full), lib = libraries[.full]!
        var r = Seeded(3)
        for m in lib.models {
            for k in m.knobs {
                let values: [KnobValue] = [k.min, k.max, k.default, .number((k.min.double + k.max.double) / 2)] + (0..<4).map { _ in randomValue(k, stereo: false, &r) }
                if k.displayType == "percent", k.min.double != 0 || k.max.double > 1.0001 { continue }    // the page shows 50% as 1%
                for v in values where k.kind != .toggle || !v.isNumber {
                    let arg: Any = switch v { case .bool(let b): b; case .number(let d): d }
                    let theirs = try page.call("((m, k, v) => formatValue(byId[m].params.find(p => p.symbolicID === k), v))", m.id, k.id, arg)
                    try #require(k.text(v) == theirs, "\(m.id) \(k.id) \(v)")
                }
            }
        }
    }

    @Test func rounding() throws {
        let page = try WebPage(.stock)
        for x in [0.5, 1.5, 2.5, -0.5, 0.05, 0.15, 0.25, 1.005, 9.995, 99.95, -0.04, 0, 1e-9, 12345.678, 0.1 + 0.2, 0.999] {
            for d in 0...3 {
                let theirs = try page.call("((x, d) => x.toFixed(d))", x, d)
                #expect(x.fixed(d) == theirs, "\(x) \(d)")
            }
        }
    }

    @Test func opensThePagesExample() throws {
        let data = try Data(contentsOf: WebPage.repo.appending(path: "tools/preset-builder/snapshot-example.json"))
        let o = try Preset.open(data) { libraries[$0]! }
        #expect(o.unknownBlocks == 0 && o.movedBlocks == 0)
        #expect(o.preset.name == "Snapshot Demo" && o.preset.blocks.count == 4)
        let page = try WebPage(.full)
        let ours = try page.call("canonFile", String(decoding: o.preset.fileData(), as: UTF8.self))
        let theirs = try page.call("(text => { adopt(text); return canon(state); })", String(decoding: data, as: UTF8.self))
        #expect(ours == theirs)
    }
}

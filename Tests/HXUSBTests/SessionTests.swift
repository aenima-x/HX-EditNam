import Foundation
import HXCore
@testable import MadeUpUnit
import Synchronization
import Testing
@testable import HXUSB

func unit(_ n: Int = 5000) -> FakeUnit {
    let u = FakeUnit()
    for i in [0, 2, 87] { u.presets[i] = ("Preset \(i)", (0..<n + i).map { (k: Int) in UInt8(truncatingIfNeeded: k &* 31 &+ i) }) }
    return u
}
private func everything(_ s: UnitSession) throws -> [String] {
    var out = try s.presetList().map { "\($0.index) \($0.name)" }
    for i in [0, 1, 2, 87] { out.append(try s.preset(at: i).map(hex) ?? "empty") }
    let c = try s.current()
    out += ["\(c.index) \(c.name)"]
    out += try s.irList().map { "\($0.slot) \($0.name) \($0.md5)" }
    return out
}
private let lib = ModelLibrary(try! .bundled(), firmware: .amps)
/// Bytes that pass for a preset, `n` long or so.
private func tinyPreset(_ n: Int) -> [UInt8] {
    MessagePack.encode(.raw(Array("l6-helix\0".utf8))) + MessagePack.encode(.raw(Array(repeating: 0, count: 48)))
        + MessagePack.encode(.map([MPPair(key: .int(0), value: .raw((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 13) }))]))
}
private func presetToSend() throws -> Preset {
    var p = Preset(firmware: .amps)
    p.name = "Sent"
    try p.place(.init(lib.models.first { $0.group == .eq && $0.hasMono }!), at: .init(path: 0, slot: 0), lib)
    p.base = try PresetBlob(syntheticBase())
    return p
}
private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

@Suite struct SessionTests {
    /// The web page's own USB code and this one, each talking to the same made-up unit: same answers, and the same
    /// bytes sent.
    @Test(arguments: [496, 100, 7]) func talksLikeTheWebPage(piece: Int) async throws {
        let mine = unit(), theirs = unit()
        mine.piece = piece; theirs.piece = piece
        let got = try await HXUnit { mine }.session(everything)
        let page = try pageSession(theirs)
        #expect(got.count == 135)                                // 128 names, 4 presets, the current one, 2 IRs
        #expect(got == page)
        #expect(mine.written == theirs.written)
        #expect(mine.problems == [] && theirs.problems == [])
        #expect(mine.closed)
    }

    @Test func readsTheRunningPreset() async throws {
        let u = unit()
        let b = try await HXUnit { u }.session { try $0.runningPreset() }
        #expect(b == u.presets[2]!.blob)
        #expect(u.requests == [22])
    }

    /// Only an HX Effects is ever opened. The others are Line 6's, as Linux lists them (sound/usb/format.c).
    @Test func opensOnlyAnHXEffects() throws {
        func device(_ product: Int, _ name: String = "", vendor: Int = 0x0E41, cls: Int = 0xEF) -> USBDevice.Identity { .init(vendor: vendor, product: product, deviceClass: cls, name: name) }
        let others = [0x4241, 0x4242, 0x4244, 0x4246, 0x4247, 0x4248, 0x4249, 0x424A, 0x424B, 0x4253].map { device($0, "Other \($0)") }
        for o in others { #expect(throws: USBError.otherModel(o.name)) { try USBDevice.pick([o]) } }
        #expect(throws: USBError.otherModel("other Line 6 device")) { try USBDevice.pick([device(0x4246)]) }
        #expect(throws: USBError.notConnected) { try USBDevice.pick([]) }
        #expect(throws: USBError.notConnected) { try USBDevice.pick([device(0x4245, vendor: 0x1234)]) }
        #expect(throws: USBError.updateMode) { try USBDevice.pick([device(0x4245, cls: 0)]) }
        #expect(try USBDevice.pick(others + [device(0x4245, "HX Effects")]) == others.count)
    }

    /// macOS's own list of what is on USB, with HX_UNIT=1 on a Mac with an HX Effects: a wrong question finds nothing, and says
    /// nothing either. It opens no device.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HX_UNIT"] != nil)) func findsTheRealUnit() throws {
        let devices = USBDevice.all().map(USBDevice.identity)
        #expect(devices.contains { $0.vendor == USBDevice.vendor && $0.product == USBDevice.product && $0.name == "HX Effects" })
        #expect(devices.contains { $0.vendor != USBDevice.vendor })
        #expect(try !HXUnit.shared.check().isEmpty)
    }

    @Test func readsTheUnitsOwnSettings() async throws {
        let u = unit()
        let (one, all) = try await HXUnit { u }.session { s in (try GlobalSetting.allCases.map { try s.isLine($0) }, try s.globals()) }
        #expect(one == [false, true, false, true])
        #expect(all.map { "\($0.group) \($0.number) \($0.value)" } == ["DSP 157 1.0", "System 0 true", "System 2 false", "System 3 true", "System 80 false"])
        #expect(u.requests == [24, 24, 24, 24, 85] && u.problems == [])
    }

    /// Changes the output level, and puts it back. HX_LEVEL=1 does it on a real unit: only that setting may change.
    private func changesAndPutsBack(_ unit: HXUnit) async throws {
        let (before, during, after) = try await unit.session { s in
            let before = try s.globals(), line = try s.isLine(.outputLevel)
            let during: [GlobalValue]
            do {
                try s.set(.outputLevel, line: !line)
                during = try s.globals()
            } catch { try s.set(.outputLevel, line: line); throw error }
            try s.set(.outputLevel, line: line)
            return (before, during, try s.globals())
        }
        #expect(zip(before, during).filter { $0 != $1 }.map(\.0).map { "\($0.group) \($0.number)" } == ["System 0"])
        #expect(before == after && before.count == during.count)
        print("levels: changed \(zip(before, during).filter { $0 != $1 }.map { "\($0.group) \($0.number) \($0.value) -> \($1.value)" }), back as it was: \(before == after)")
    }
    @Test func changesASetting() async throws {
        let u = unit()
        try await changesAndPutsBack(HXUnit { u })
        #expect(u.problems == [])
        u.refusesChanges = true
        await #expect(throws: USBError.self) { try await HXUnit { u }.session { try $0.set(.inputLevel, line: true) } }
        #expect(u.settings[80] == .bool(false))
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HX_LEVEL"] != nil)) func changesASettingOfARealUnit() async throws {
        try await changesAndPutsBack(.shared)
    }

    @Test func dropsWhatTheLastSessionLeft() async throws {
        let u = unit()
        u.leftovers = [Array(repeating: 7, count: 40), [1, 2, 3]]
        #expect(try await HXUnit { u }.session { try $0.current() } == PresetEntry(index: 2, name: "Preset 2"))
    }

    @Test func opensAgainAfterAWrongServiceAnswer() async throws {
        let bad = unit(), good = unit(), opened = Mutex<[ContinuousClock.Instant]>([])
        bad.badServiceAnswer = true
        let u = HXUnit { opened.withLock { $0.append(.now); return $0.count == 1 ? bad : good } }
        #expect(try await u.session { try $0.current().index } == 2)
        #expect(bad.closed && good.closed && bad.requests == [])
        let t = opened.withLock { $0 }
        #expect(t.count == 2 && t[1] - t[0] >= HXUnit.gap)
    }

    /// The first answer without its beginning: nothing was done yet, so it starts over. Later on, it says so.
    @Test func startsOverWhenTheFirstAnswerIsMixedUp() async throws {
        let bad = unit(), good = unit(), count = Mutex(0)
        bad.cutAnswer = 1                                       // the list's; someone else's answer comes before it
        let u = HXUnit { count.withLock { $0 += 1; return $0 == 1 ? bad : good } }
        #expect(try await u.session { try $0.presetList() }.count == 128)
        #expect(bad.closed && good.closed && bad.requests == [1] && good.requests == [1])
        let always = HXUnit { let u = unit(); u.cutAnswer = 1; return u }
        await #expect(throws: USBError.self) { try await always.session { try $0.presetList() } }
        let later = unit(), opened = Mutex(0)
        later.cutAnswer = 2
        await #expect(throws: USBError.self) { try await HXUnit { opened.withLock { $0 += 1 }; return later }.session { s in _ = try s.current(); return try s.presetList() } }
        #expect(opened.withLock { $0 } == 1 && later.closed)
    }

    @Test func saysWhenTheUnitIsGoneOrSilent() async {
        let gone = unit(), silent = unit()
        gone.unplugAfter = 12; silent.silent = true
        async let a = #expect(throws: USBError.unplugged) { try await HXUnit { gone }.session(everything) }
        async let b = #expect(throws: USBError.silent("The unit didn't answer the connect message")) { try await HXUnit { silent }.session(everything) }
        _ = await (a, b)
        #expect(gone.closed && silent.closed)
    }

    @Test func cancellingStillClosesProperly() async throws {
        let u = unit(), started = AsyncStream<Void>.makeStream()
        let task = Task { try await HXUnit { u }.session { s in
            _ = try s.preset(at: 0)
            started.continuation.yield()
            while true { _ = try s.preset(at: 0) }
        } }
        for await _ in started.stream { break }
        task.cancel()
        await #expect(throws: USBError.cancelled) { try await task.value }
        #expect(u.closed && u.problems == [])
        let goodbyes = u.written.suffix(3).filter { (p: [UInt8]) in p[11] == 0x02 }
        #expect(goodbyes.count == 2)                            // from both connections
    }

    @Test func beatsWhileIdle() throws {
        let u = unit(), ch = Channel(u, hostPort: 0x1001, unitPort: 0x03EF)
        try ch.open()
        for _ in 0..<13 { try ch.pump(0.1) }
        let beats = u.written.filter { (p: [UInt8]) in p[11] == 0x10 }
        #expect(beats.count == 1)
        #expect(u.problems == [])
    }

    /// Storing is the page's exchange too, byte for byte, damaged first copy included.
    @Test(arguments: [0, 1]) func storesLikeTheWebPage(scrambles: Int) async throws {
        let mine = unit(), theirs = unit(), blob = try PresetBlob(tinyPreset(900))
        mine.scrambles = scrambles; theirs.scrambles = scrambles
        try await HXUnit { mine }.session { try $0.store(blob, name: "Año", at: 126) }
        _ = try pageSession(theirs, """
        const blob = Uint8Array.from(Buffer.from("\(hex(blob.bytes))", "hex")), sleep = ms => new Promise(r => setTimeout(r, ms));
        for (let k = 0; k < 3; k++) {
          if (k) await sleep(1000);
          await api.presetWrite(126, blob, "A\\u00f1o", sleep);   // Process would take the letter apart
          const back = await api.presetRead(126);
          if (back.length === blob.length && back.every((x, i) => x === blob[i])) break;
        }
        return [];
        """)
        #expect(mine.presets[126]!.blob == blob.bytes && mine.presets[126]!.name == "Año")
        #expect(mine.requests == theirs.requests && mine.problems == [] && theirs.problems == [])
        #expect(beatless(mine) == beatless(theirs))
    }

    @Test func aSlotThatStaysDamagedIsNeverLoaded() async throws {
        let u = unit(), p = try presetToSend()
        u.scrambles = 3
        await #expect(throws: USBError.damaged("32C")) {
            try await HXUnit { u }.session { try $0.send(Sending(p, lib, to: 126, replacing: nil, loads: true)) { _ in } }
        }
        #expect(u.requests.filter { $0 == 8 }.count == 3 && !u.requests.contains(20) && u.loaded == 2 && u.problems == [])
    }

    @Test func storingIsNotCutShort() async throws {
        let u = unit(), started = AsyncStream<Void>.makeStream(), p = try presetToSend()
        u.presets[126] = ("Old", [1, 2, 3])
        u.saysDone = false                                      // a slow one: five seconds
        let task = Task { try await HXUnit { u }.session { s in
            try s.send(Sending(p, lib, to: 126, replacing: [1, 2, 3], loads: true)) { old in
                #expect(old == [1, 2, 3])
                started.continuation.yield()
            }
        } }
        for await _ in started.stream { break }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let sent = try await task.value
        #expect(sent.loadProblem != nil && !sent.loaded)
        #expect(u.presets[126]!.blob == sent.bytes.bytes && u.requests.suffix(2) == [254, 4] && u.problems == [] && u.closed)
    }

    @Test func sendsAndLoads() async throws {
        let u = unit(), p = try presetToSend()
        let sent = try await HXUnit { u }.session { try $0.send(Sending(p, lib, to: 126, replacing: nil, loads: true)) { _ in Issue.record("nothing to keep") } }
        #expect(sent.loaded && u.loaded == 126 && u.presets[126]!.name == "Sent" && u.problems == [])
        #expect(try Preset.read(sent.bytes, name: "Sent", lib).preset.blocks == p.blocks)
    }

    /// Whatever is wrong before the write, the unit isn't touched.
    @Test func nothingIsWrittenWhenSomethingIsWrong() async throws {
        let p = try presetToSend()
        struct NoRoom: Error {}
        var empty = p
        empty = Preset(firmware: .amps)
        for (what, preset, replacing) in [("changed", p, [9] as [UInt8]?), ("no blocks", empty, [1, 2, 3]), ("no copy", p, [1, 2, 3])] {
            let u = unit()
            u.presets[0] = ("Base", p.base!.bytes)
            u.presets[126] = ("Old", [1, 2, 3])
            await #expect(throws: (any Error).self, "\(what)") {
                try await HXUnit { u }.session { try $0.send(Sending(preset, lib, to: 126, replacing: replacing, loads: true)) { _ in throw NoRoom() } }
            }
            #expect(!u.requests.contains { [8, 20, 254, 255].contains($0) } && u.presets[126]!.blob == [1, 2, 3], "\(what)")
        }
    }

    @Test func backsUpAndOpensTheFile() async throws {
        let u = unit(300)
        let b = try await HXUnit { u }.session { try $0.backup() }
        #expect(b.presets.map(\.slot) == ["1A", "1C", "22D"])
        let blobs: [[UInt8]?] = [0, 2, 87].map { (i: Int) in u.presets[i]!.blob }
        #expect(b.presets.map(\.bytes) == blobs)
        let data = try b.fileData()
        #expect(try Backup.open(data) == b)
        #expect(throws: USBError.self) { try Backup.open(Data("{}".utf8)) }
    }
}

/// What was sent on each connection, but for the heartbeats and acknowledgements, which go by the clock.
func beatless(_ u: FakeUnit) -> [[UInt8]] { u.written.filter { $0[3] == 0x28 || $0[11] == 0x04 }.map { p in Array(p[0..<9] + p[10..<12] + p[16...]) } }

private let readEverything = """
      const out = (await api.presetList()).map(p => p.index + " " + p.name);
      for (const i of [0, 1, 2, 87]) { const b = await api.presetRead(i); out.push(b ? Buffer.from(b).toString("hex") : "empty"); }
      const c = await api.current(); out.push(c.index + " " + c.name);
      for (const e of await api.list()) out.push(e.slot + " " + e.name + " " + e.md5);
      return out;
"""

/// Runs web/flasher.js in Node against `unit`: what it writes goes to the unit, what the unit sends goes back.
func pageSession(_ unit: FakeUnit, _ work: String = readEverything) throws -> [String] {
    let repo = (0..<3).reduce(URL(filePath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appending(path: "hx-effects-nam-lite")
    let node = Process(), input = Pipe(), output = Pipe()
    node.executableURL = URL(filePath: "/usr/bin/env")
    node.arguments = ["node", "-e", """
    const F = require(process.argv[1]), rl = require("readline").createInterface({ input: process.stdin });
    const queue = [], waiting = [], writes = [];
    const give = () => { while (queue.length && waiting.length) waiting.shift()({ status: "ok", data: new DataView(queue.shift().buffer) }); };
    rl.on("line", l => { if (l === "ok") writes.shift()({ status: "ok" }); else { queue.push(Uint8Array.from(Buffer.from(l, "hex"))); give(); } });
    const dev = { deviceClass: 0xEF, vendorId: 0x0E41, productId: 0x4245, configuration: {}, open: async () => {}, close: async () => {},
      claimInterface: async () => {}, releaseInterface: async () => {},
      transferIn: () => new Promise(r => { waiting.push(r); give(); }),
      transferOut: (e, b) => new Promise(r => { writes.push(r); console.log("w " + Buffer.from(b).toString("hex")); }) };
    F.irSession({ usb: { getDevices: async () => [dev] } }, async api => {
      \(work)
    }).then(r => { console.log("r " + JSON.stringify(r)); process.exit(0); }, e => { console.log("e " + e.message); process.exit(1); });
    """, repo.appending(path: "web/flasher.js").path]
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
    node.environment = env
    node.standardInput = input
    node.standardOutput = output
    try node.run()
    var pending = Data()
    while true {
        while let end = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[pending.startIndex..<end], as: UTF8.self), rest = String(line.dropFirst(2))
            pending = Data(pending[pending.index(after: end)...])
            if line.hasPrefix("r ") { return try JSONDecoder().decode([String].self, from: Data(rest.utf8)) }
            guard line.hasPrefix("w ") else { throw USBError.unexpected("flasher.js: \(rest)") }
            let d = rest.utf8.map { UInt8(Character(Unicode.Scalar($0)).hexDigitValue!) }
            try unit.write(stride(from: 0, to: d.count, by: 2).map { d[$0] << 4 | d[$0 + 1] })
            var back = ""
            while let p = unit.next() { back += hex(p) + "\n" }
            try input.fileHandleForWriting.write(contentsOf: Data((back + "ok\n").utf8))
        }
        let more = output.fileHandleForReading.availableData
        guard !more.isEmpty else { throw USBError.unexpected("Node stopped (is it installed?)") }
        pending += more
    }
}

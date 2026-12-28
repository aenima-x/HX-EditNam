import CryptoKit
import Foundation
import HXCore
@testable import MadeUpUnit
import Testing
@testable import HXUSB

@Suite struct CaptureTests {
    /// The same samples as web/nam2ir-core.js, bit for bit (the level match may differ in the last bit of a sum).
    @Test(arguments: [(1, 12.5, false), (2, nil, true), (3, 18.0, false)] as [(UInt64, Double?, Bool)])
    func convertsLikeTheWebPage(seed: UInt64, dbu: Double?, slimmable: Bool) throws {
        let file = madeUpCapture(seed: seed, dbu: dbu, slimmable: slimmable), url = URL.temporaryDirectory.appending(path: "hx-\(UUID()).nam")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let theirs = try node("""
        const N = require(process.argv[1] + "/web/nam2ir-core.js"), t = require("fs").readFileSync(process.argv[2], "utf8");
        for (const match of [false, true]) { const r = N.convert(t, { match }); console.log(Buffer.from(r.wav).toString("hex")); }
        """, url.path).split(separator: "\n").map(String.init)
        let c = try NAMCapture(file: file)
        #expect(c.name == "Made up" && c.warning == nil && theirs.count == 2)
        #expect(irWave(try c.samples(matched: false)).map { String(format: "%02x", $0) }.joined() == theirs[0])
        let ours = floats(Array(irWave(try c.samples()).dropFirst(44))), page = floats(stride(from: 88, to: theirs[1].count, by: 2).map { i in
            let a = theirs[1].utf8.dropFirst(i).prefix(2).map { UInt8(Character(Unicode.Scalar($0)).hexDigitValue!) }
            return a[0] << 4 | a[1]
        })
        #expect(ours.count == 2048 && page.count == 2048)
        #expect(zip(ours, page).allSatisfy { abs($0 - $1) <= 1e-6 * max(1, abs($1)) })
    }
    private func floats(_ b: [UInt8]) -> [Float] { stride(from: 0, to: b.count, by: 4).map { Float(bitPattern: LE.u32(b, $0)) } }

    @Test func refusesWhatTheUnitCantPlay() throws {
        for bad in ["", "{}", #"{"architecture":"LSTM","config":{},"weights":[]}"#] { #expect(throws: PresetError.self) { try NAMCapture(file: Data(bad.utf8)) } }
        var d = try JSONSerialization.jsonObject(with: madeUpCapture(seed: 1)) as! [String: Any]
        d["weights"] = [1.0, 2]
        #expect(throws: PresetError.self) { try NAMCapture(file: JSONSerialization.data(withJSONObject: d)) }
        #expect(try NAMCapture(file: madeUpCapture(seed: 1, rate: 44100)).warning != nil)
    }

    private func capture(_ seed: UInt64) throws -> SlotCapture { try SlotCapture(name: "Capture \(seed)", samples: NAMCapture(file: madeUpCapture(seed: seed)).samples(matched: false)) }

    @Test func storesLikeTheWebPage() async throws {
        let mine = unit(), theirs = unit(), c = try capture(1)
        try await HXUnit { mine }.session { try $0.store(c, in: 21, expecting: "", keepCopy: nil) }
        _ = try pageSession(theirs, """
        const s = Uint8Array.from(Buffer.from("\(c.samples.map { String(format: "%02x", $0) }.joined())", "hex")), md5 = b => require("crypto").createHash("md5").update(b).digest("hex");
        await api.list();
        await api.putNam(21, s, "Capture 1", md5(s), md5, ms => new Promise(r => setTimeout(r, ms)));
        return [];
        """)
        #expect(mine.irs[21]!.samples == c.samples && mine.irs[21]!.name == "Capture 1")
        #expect(mine.irWrites.map(\.samples) == [c.muted, c.samples] && theirs.irWrites.map(\.samples) == [c.muted, c.samples])
        #expect(mine.requests == theirs.requests && mine.problems == [] && theirs.problems == [])
        #expect(beatless(mine) == beatless(theirs))
    }

    @Test func keepsWhatItReplacesOrWritesNothing() async throws {
        struct NoRoom: Error {}
        let a = try capture(1), b = try capture(2)
        for (expecting, fails) in [(a.md5, false), (a.md5, true), ("", false)] {
            let u = unit()
            u.irs[5] = ("Mine", a.samples)
            let kept = Kept()
            let result = await Result { try await HXUnit { u }.session { try $0.store(b, in: 5, expecting: expecting) { e, s in
                if fails { throw NoRoom() }
                kept.set(e.name, s)
            } } }
            let good = expecting == a.md5 && !fails
            #expect(((try? result.get()) != nil) == good)
            #expect(u.irs[5]!.samples == (good ? b.samples : a.samples) && u.irWrites.count == (good ? 2 : 0) && u.problems == [])
            #expect(kept.value?.1 == (good ? a.samples : nil))
        }
    }
    @Test func renamesLikeTheWebPage() async throws {
        let mine = unit(), theirs = unit(), c = try capture(1)
        for u in [mine, theirs] { u.irs[5] = ("Old", c.samples) }
        try await HXUnit { mine }.session { try $0.rename(slot: 5, to: " Ñu ", expecting: c.md5) }
        _ = try pageSession(theirs, "await api.rename(5, \"\\u00d1u\", ms => new Promise(r => setTimeout(r, ms))); return [];")
        #expect(mine.irs[5]!.name == "Ñu" && theirs.irs[5]!.name == "Ñu" && mine.irs[5]!.samples == c.samples)
        #expect(mine.requests == theirs.requests && beatless(mine) == beatless(theirs) && mine.problems == [])
    }
    @Test func deletesWhatWasReadAndKeepsIt() async throws {
        let u = unit(), c = try capture(1), kept = Kept(), h = HXUnit { u }
        u.irs[5] = ("Mine", c.samples)
        await #expect(throws: USBError.self) { try await h.session { try $0.remove(slot: 5, expecting: "another") { _, _ in } } }
        await #expect(throws: USBError.self) { try await h.session { try $0.remove(slot: 5, expecting: c.md5) { _, _ in throw USBError.refused("no room") } } }
        #expect(u.irs[5] != nil && !u.requests.contains(15))
        try await h.session { try $0.remove(slot: 5, expecting: c.md5) { e, s in kept.set(e.name, s) } }
        #expect(u.irs[5] == nil && u.irs[1] != nil && kept.value?.0 == "Mine" && kept.value?.1 == c.samples && u.problems == [])
        #expect(u.requests.suffix(4) == [13, 11, 15, 13])
    }
    /// An IR isn't muted, but a capture in its place is, first. Captures don't go where NAM can't reach.
    @Test func storesIRs() async throws {
        let u = unit(), c = try capture(1), h = HXUnit { u }
        let ir = SlotCapture(name: "Cab", samples: [UInt8](repeating: 0, count: 8188) + [0, 0, 0x80, 0x3F])
        #expect(c.isNAM && !ir.isNAM)
        try await h.session { try $0.store(ir, in: 128, expecting: "", keepCopy: nil) }
        #expect(u.irWrites.map(\.samples) == [ir.samples] && u.irs[128]?.name == "Cab")
        u.irs[4] = ("Amp", c.samples)
        try await h.session { try $0.store(ir, in: 4, expecting: c.md5, keepCopy: nil) }
        #expect(u.irWrites.dropFirst().map(\.samples) == [c.muted, ir.samples])
        await #expect(throws: USBError.self) { try await h.session { try $0.store(c, in: 22, expecting: "", keepCopy: nil) } }
        #expect(u.irWrites.count == 3 && u.problems == [])
    }
    private final class Kept: @unchecked Sendable { var value: (String, [UInt8])?; func set(_ n: String, _ s: [UInt8]) { value = (n, s) } }

    @Test func names() {
        #expect(SlotCapture(name: "  ", samples: []).name == "Capture")
        #expect(SlotCapture(name: String(repeating: "ñ", count: 80), samples: []).name.utf8.count == 60)
    }
}
private extension Result where Failure == any Error {
    init(_ work: () async throws -> Success) async { do { self = .success(try await work()) } catch { self = .failure(error) } }
}
private func node(_ script: String, _ argument: String) throws -> String {
    let repo = (0..<3).reduce(URL(filePath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appending(path: "hx-effects-nam-lite")
    let p = Process(), out = Pipe()
    p.executableURL = URL(filePath: "/usr/bin/env")
    p.arguments = ["node", "-e", script, repo.path, argument]
    p.environment = ProcessInfo.processInfo.environment.merging(["PATH": (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"]) { $1 }
    p.standardOutput = out
    try p.run()
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: d, as: UTF8.self)
}

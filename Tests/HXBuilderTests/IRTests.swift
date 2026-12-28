import AVFoundation
import Foundation
@testable import HXCore
@testable import HXUSB
@testable import MadeUpUnit
import Testing
@testable import HXBuilder

/// Your own files in a made-up unit's IR slots.
@MainActor @Suite struct IRTests {
    private func wave(_ x: [[Float]], _ rate: Double, _ url: URL) throws {
        let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: x.count, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true],
                                commonFormat: .pcmFormatFloat32, interleaved: false)
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(x[0].count))!
        b.frameLength = b.frameCapacity
        for (c, v) in x.enumerated() { for (i, s) in v.enumerated() { b.floatChannelData![c][i] = s } }
        try f.write(from: b)
    }
    private func floats(_ b: [UInt8]) -> [Float] { stride(from: 0, to: b.count, by: 4).map { Float(bitPattern: LE.u32(b, $0)) } }
    private func setUp() async throws -> (AppController, FakeUnit, URL, IRLibrary) {
        let (a, u, folder) = try await start()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (a, u, folder, a.irs)
    }
    private func copies(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("IR ") }.sorted() }

    @Test func readsSoundFiles() throws {
        let folder = URL.temporaryDirectory.appending(path: "hx-\(UUID())"), url = folder.appending(path: "My Cab.wav")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // as it is, the left channel, filled with silence
        let x = (0..<500).map { Float(exp(-Double($0) / 60) * cos(Double($0) * 0.3)) }
        try wave([x, x.map { -$0 }], 48000, url)
        let f = try SlotFile(url)
        #expect(f.name == "My Cab" && f.note == nil && floats(f.samples) == x + Array(repeating: 0, count: 1548))
        // at other rates: as long, and as loud at every frequency an IR is for
        func gain(_ y: [Float], _ hz: Double, _ rate: Double) -> Double {
            var re = 0.0, im = 0.0
            for (n, v) in y.enumerated() { re += Double(v) * cos(2 * .pi * hz * Double(n) / rate); im += Double(v) * sin(2 * .pi * hz * Double(n) / rate) }
            return 20 * log10(hypot(re, im))
        }
        for rate in [44100.0, 96000] {
            let y = (0..<Int(rate / 48)).map { n in let t = Double(n) / rate; return Float(exp(-t * 900) * (cos(2 * .pi * 700 * t) + 0.4 * cos(2 * .pi * 4000 * t)) * min(1, t * 8000)) }
            try? FileManager.default.removeItem(at: url)
            try wave([y], rate, url)
            let z = floats(try SlotFile(url).samples)
            #expect(z.count == 2048)
            for hz in [100.0, 700, 2000, 4000, 8000] { #expect(abs(gain(z, hz, 48000) - gain(y, hz, rate)) < 0.1, "\(hz) Hz from \(rate)") }
        }
        // too long: cut, and said
        try? FileManager.default.removeItem(at: url)
        try wave([(0..<48000 * 3).map { Float($0 % 100) / 100 }], 48000, url)
        let long = try SlotFile(url)
        #expect(long.samples.count == 8192 && long.note != nil)
        // nothing in it, or no sound at all
        try? FileManager.default.removeItem(at: url)
        try wave([Array(repeating: 0, count: 900)], 48000, url)
        #expect(throws: SlotFile.Failure.self) { try SlotFile(url) }
        try Data("hello".utf8).write(to: url)
        #expect(throws: SlotFile.Failure.self) { try SlotFile(url) }
    }

    @Test func addsYourOwnFiles() async throws {
        let (a, u, folder, l) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let nam = folder.appending(path: "My Amp.nam"), cab = folder.appending(path: "Cab.wav"), bad = folder.appending(path: "Old.nam")
        try madeUpCapture(seed: 1).write(to: nam)
        try wave([[1, 0.5, 0.25]], 48000, cab)
        try Data("{}".utf8).write(to: bad)
        await l.look()
        #expect(l.isNAM(1) == false && l.isNAM(2) == nil && l.entry(1)?.name == "Cab é")
        // before the unit is read, all there is is numbers
        #expect(IRLibrary(unit: UnitLibrary(unit: HXUnit { u }), folder: nil, library: { a.editor.lib }).choices(nam: true, in: 1...21, now: 1) == nil)
        // each to its first empty slot, and what can't go is told
        await l.add([nam, bad, cab])
        #expect(u.irs[2]?.name == "My Amp" && u.irs[22]?.name == "Cab" && l.isProblem && l.status.contains("Old.nam") && l.status.contains("Model 2"), "\(l.status)")
        #expect(l.isNAM(2) == true && l.isNAM(22) == false && a.unit.irs?[2] == "My Amp")
        // a NAM block picks from the captures, an IR block from the IRs; what a block has now stays, whatever it is
        #expect(l.choices(nam: true, in: 1...21, now: 2) == [.init(id: 2, title: "2  My Amp")])
        #expect(l.choices(nam: true, in: 1...21, now: 1)?.map(\.title) == ["1  Cab é (an IR)", "2  My Amp"])
        #expect(l.choices(nam: true, in: 1...21, now: 9)?.map(\.title) == ["2  My Amp", "9  (empty)"])
        #expect(l.choices(nam: false, in: 1...128, now: 1)?.map(\.id) == [1, 22])
        #expect(l.choices(nam: false, in: 1...128, now: 2)?.map(\.title) == ["1  Cab é", "2  My Amp (a NAM capture)", "22  Cab"])
        // the same one isn't sent again
        let writes = u.irWrites.count
        await l.add([nam])
        #expect(l.isProblem && u.irWrites.count == writes)
        // a capture doesn't go where NAM can't play it
        let other = folder.appending(path: "Other.wav")         // converted already, as HX Edit takes them
        try irWave(NAMCapture(file: madeUpCapture(seed: 2)).samples(matched: false)).write(to: other)
        await l.add([other], to: 30)
        #expect(l.isProblem && u.irs[30] == nil)
        // over another, only after a yes, and with a copy
        var asked: [String] = [], says = false
        l.confirm = { t, _, _ in asked.append(t); return says }
        await l.add([other], to: 2)
        #expect(asked.count == 1 && u.irWrites.count == writes)
        says = true
        let old = u.irs[2]!.samples
        await l.add([other], to: 2)
        #expect(u.irs[2]!.samples != old && !l.isProblem)
        let copy = try #require(copies(folder).first)
        #expect(try copies(folder).count == 1 && SlotFile(folder.appending(path: copy)).samples == old)     // and it comes back whole
        #expect(u.problems == [])
    }

    @Test func renamesExportsAndDeletes() async throws {
        let (a, u, folder, l) = try await setUp(), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        let samples = try NAMCapture(file: madeUpCapture(seed: 1)).samples(matched: false)
        u.irs[3] = ("Amp", samples)
        // a preset that uses it, live
        let nam = try #require(e.lib.models.first { $0.name == "NAM A2 Lite" })
        var p = Preset(firmware: .amps), b = Preset.Block(nam)
        b.values["Index"] = .number(3)
        try p.place(b, at: .init(path: 0, slot: 0), e.lib)
        u.presets[7] = ("Uses it", try p.build(on: PresetBlob(syntheticBase()), e.lib).bytes)
        a.staysLive = true
        await a.unit.read()
        for _ in 0..<600 where !a.live.isInStep { try await Task.sleep(for: .milliseconds(20)) }
        await l.look()
        #expect(l.users == [3: ["2D Uses it"]] && l.isNAM(3) == true)
        await l.rename(3, to: "  My Amp ")
        #expect(u.irs[3]?.name == "My Amp" && u.irs[3]!.samples == samples && l.entry(3)?.name == "My Amp")
        let out = folder.appending(path: "out.wav")
        await l.export(3, to: out)
        #expect(try SlotFile(out).samples == samples)
        var told: [String] = [], says = false
        l.confirm = { _, t, _ in told.append(t); return says }
        await l.delete([3, 9])
        #expect(told.count == 1 && told[0].contains("2D Uses it") && u.irs[3] != nil)
        says = true
        await l.delete([1, 3])
        #expect(u.irs.isEmpty && l.entry(3) == nil && !l.isProblem)
        #expect(try copies(folder).count == 2)
        // live editing went on
        for _ in 0..<600 where !a.live.isInStep { try await Task.sleep(for: .milliseconds(20)) }
        #expect(a.live.isInStep)
        await a.unit.stop()
        #expect(u.problems == [])
    }
}

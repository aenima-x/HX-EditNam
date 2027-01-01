import AppKit
import Foundation
@testable import HXCore
@testable import HXUSB
@testable import MadeUpUnit
import SwiftUI
import Testing
@testable import HXBuilder

/// The README's pictures, of a made-up unit with made-up presets: HX_SCREENSHOTS=folder, and HX_ARTWORK for the drawings.
extension Windows { @MainActor @Suite(.serialized) struct Screenshots {
    private nonisolated static let folder = ProcessInfo.processInfo.environment["HX_SCREENSHOTS"]

    /// `part`: what to keep of it, in points from the top left.
    private func take(_ name: String, _ view: some View, _ width: CGFloat, _ height: CGFloat, title: String = "", isMain: Bool = false, sharp: Bool = true, part: [(String, CGRect)] = []) async throws {
        let w = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height), styleMask: isMain ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = title
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = NSHostingView(rootView: view)
        w.setContentSize(.init(width: width, height: height))
        w.orderFrontRegardless()
        defer { w.close() }
        try await Task.sleep(for: .seconds(2))
        func save(_ i: CGImage, _ name: String) throws {
            try NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(to: URL(filePath: Self.folder!).appending(path: name + ".png"))
        }
        if !name.isEmpty { try save(#require(picture(of: w, sharp: sharp)), name) }
        for (name, r) in part {
            let all = try #require(picture(of: w, sharp: true)), k = CGFloat(all.width) / width
            try save(#require(all.cropping(to: r.applying(.init(scaleX: k, y: k)))), name)
        }
    }
    private func main(_ a: AppController, favorites: Bool = false) -> some View {
        MainView(showsFavorites: favorites).environment(a).environment(a.editor).environment(a.unit)
    }

    /// A unit that somebody plays, live on "Sunday Lead".
    private func unit() async throws -> (AppController, FakeUnit, URL) {
        let (a, u, folder) = try await start(), lib = a.editor.lib, base = try PresetBlob(syntheticBase())
        func model(_ n: String) -> EffectModel { lib.models.first { !$0.legacy && ($0.line6Name ?? $0.name) == n && $0.hasMono }! }
        func preset(_ blocks: [(Int, Int, String)], _ change: (inout Preset) throws -> Void = { _ in }) throws -> [UInt8] {
            var p = Preset(firmware: .amps)
            for (path, i, n) in blocks { try p.place(.init(model(n)), at: place(path, i), lib) }
            try change(&p)
            return try p.build(on: base, lib).bytes
        }
        let nam = try NAMCapture(file: madeUpCapture(seed: 1)).samples(matched: false)
        func capture(_ n: UInt8) -> [UInt8] { var s = nam; s[8191] = n; return s }
        func cab(_ n: UInt8) -> [UInt8] { Array(repeating: n, count: 8192) }
        u.irs = [1: ("Tweed Clean", capture(0)), 2: ("Plexi Crunch", capture(1)), 3: ("Brown Lead", capture(2)), 4: ("My Practice Amp", capture(3)), 6: ("Blackface Edge", capture(4)),
                 8: ("4x12 Greenback SM57", cab(1)), 9: ("4x12 V30 Ribbon", cab(2)), 10: ("1x12 Open Back", cab(3)), 12: ("Acoustic Body", cab(4)), 22: ("Bass 8x10", cab(5))]
        let lead = try preset([(0, 0, "Red Squeeze"), (0, 1, "Scream 808"), (0, 2, "NAM A2 Lite"), (0, 4, "70s Chorus"), (0, 5, "Transistor Tape"), (0, 7, "Glitz"), (1, 6, "Simple EQ")]) { p in
            p[place(0, 2)]!.values["Index"] = .number(2)
            p.snapshotNames = ["VERSE", "CHORUS", "SOLO", "AMBIENT"]
            for (at, f) in [(place(0, 1), 1), (place(0, 4), 2), (place(0, 5), 3), (place(0, 7), 4)] { p[at]!.footswitch = f }
            let drive = model("Scream 808"), delay = model("Transistor Tape")
            for (f, m, at, id) in [(5, delay, place(0, 5), "Mix"), (6, drive, place(0, 1), "Gain")] { p.setSwitch(f, of: m.knobs.first { $0.id == id }!, at: at, lib) }
            p.setSwitchValue(.number(0.25), pressed: false, of: delay.knobs.first { $0.id == "Mix" }!, at: place(0, 5))
            p.setSwitchValue(.number(0.6), pressed: true, of: delay.knobs.first { $0.id == "Mix" }!, at: place(0, 5))
            p.switches = [.init(label: "Drive", colour: 6), .init(label: "Chorus", colour: 8), .init(label: "Tape Echo", colour: 4), .init(label: "Big Verb", colour: 9), .init(label: "Echo Up", colour: 7), .init(label: "Solo Boost", colour: 2)]
        }
        let names = ["Clean Machine", "Edge of Breakup", "Sunday Lead", "Fuzz Garden", "Slapback Twang", "Dotted Eighths", "Ambient Swells", "Funk Quack", "Tweed Blues", "Brown Sound", "Shoegaze Wall", "Acoustic Set",
                     "Rockabilly", "Reggae Skank", "Heavy Rhythm", "Heavy Lead"]
        let other = try preset([(0, 0, "Red Squeeze"), (0, 3, "Simple Delay"), (0, 5, "Glitz")]), withNAM = try preset([(0, 0, "NAM A2 Lite"), (0, 4, "Glitz")]) { $0[place(0, 0)]!.values["Index"] = .number(2) }
        u.presets = [:]
        for (i, n) in names.enumerated() { u.presets[i] = (n, i == 2 ? lead : i % 5 == 4 ? withNAM : other) }
        await a.unit.read()
        a.staysLive = true
        a.live.start()
        for _ in 0..<400 where !a.live.isInStep { try await Task.sleep(for: .milliseconds(20)) }
        try #require(a.live.isInStep && a.editor.preset.blocks.count == 7)
        return (a, u, folder)
    }

    @Test(.enabled(if: folder != nil)) func editor() async throws {
        let (a, _, folder) = try await unit(), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        e.selection = .place(place(0, 5))
        // something changed and not saved, to show its dot
        let echo = try #require(e.preset[place(0, 5)]), feedback = try #require(e.lib[echo.model]?.knobs.first { $0.id == "Feedback" })
        e.set(.number(0.45), of: feedback, at: place(0, 5))
        for _ in 0..<200 where !(a.live.isInStep && e.hasChanges) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(a.live.isInStep && a.isUnsaved(row: 2))
        try await take("editor", main(a), 1320, 890, isMain: true, sharp: false, part: [("chain", .init(x: 236, y: 122, width: 782, height: 386)), ("presets", .init(x: 0, y: 54, width: 232, height: 520)), ("models", .init(x: 1025, y: 54, width: 295, height: 640))])
        e.selection = .place(place(0, 2))
        await a.irs.look()                                      // as the block does: live editing goes on after it
        for _ in 0..<500 where !a.live.isInStep { try await Task.sleep(for: .milliseconds(20)) }
        try await take("", main(a), 1320, 910, isMain: true, part: [("nam", .init(x: 236, y: 504, width: 818, height: 400))])
        a.tab = .switches
        a.footswitch = 5
        for _ in 0..<500 where !a.live.isInStep { try await Task.sleep(for: .milliseconds(20)) }
        #expect(a.live.isInStep)
        try await take("footswitches", main(a), 1320, 960, isMain: true, sharp: false)
        a.tab = .blocks
        for (p, n) in [(place(0, 5), "Wide tape echo"), (place(0, 1), "Always-on drive"), (place(0, 7), "Church reverb"), (place(0, 0), "Funk squeeze")] { try a.favorites.add(e.preset[p]!, as: n, snapshot: 0, firmware: .amps) }
        try await take("", main(a, favorites: true), 1320, 860, isMain: true, part: [("favorites", .init(x: 1062, y: 54, width: 258, height: 460))])
        await a.live.stop()
    }
    @Test(.enabled(if: folder != nil)) func commands() async throws {
        let (a, _, folder) = try await unit()
        defer { try? FileManager.default.removeItem(at: folder) }
        a.tab = .commands
        a.editor.edit("") { try $0.add(CommandExample.all[0]) }
        try await take("", main(a), 1320, 860, isMain: true, part: [("commands", .init(x: 236, y: 226, width: 818, height: 426))])
        await a.live.stop()
        try await take("send", SendView().environment(a).environment(a.editor).environment(a.unit), 460, 330)
        await a.irs.look()
        try await take("irs", IRWindow(kind: .all).environment(a.irs).environment(a.unit), 760, 680, title: "IRs and NAM Captures")
        try await take("settings", SettingsView().environment(a.unit), 400, 330)
        try await take("firmware", FirmwareView().environment(a), 420, 400)
    }
    @Test(.enabled(if: folder != nil)) func tones() async throws {
        let t = try await ToneSetUp()
        func tone(_ id: Int, _ title: String, _ who: String, _ about: String) -> String {
            #"{"id":\#(id),"title":"\#(title)","description":"\#(about)","gear":"amp","format":"nam","images":[],"user":{"username":"\#(who)","avatar_url":null},"license":"cc-by","url":"https://www.tone3000.com/tones/\#(id)","a2_models_count":3}"#
        }
        let first = tone(7, "British Stack, Full Set", "made_up_player", "From clean to full crunch, one capture for each setting of the gain.")
        t.answers["/tones/favorited"] = (200, #"{"data":[\#([first, tone(8, "Tweed Combo", "another_player", ""), tone(9, "Boutique Clean", "studio_example", ""), tone(10, "Modern High Gain", "made_up_player", "")].joined(separator: ","))]}"#)
        t.answers["/tones/7"] = (200, first)
        t.answers["/models"]!.1 = t.answers["/models"]!.1.replacing("Clean", with: "Gain 3 - Clean").replacing("Crunch", with: "Gain 6 - Crunch").replacing("Odd", with: "Gain 9 - Lead")
        t.answers["/f/3"] = t.answers["/f/1"]
        await t.tones.start(); await t.tones.open(7)
        await t.tones.save(t.tones.captures![1])
        try #require(!t.tones.isProblem)
        try await take("tone3000", ToneWindow().environment(t.tones).environment(t.app.unit), ToneWindow.size.width, ToneWindow.size.height, title: "TONE3000", sharp: false)
    }
}}

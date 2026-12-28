import AppKit
import Foundation
@testable import HXCore
@testable import HXUSB
@testable import MadeUpUnit
import SwiftUI
import Testing
@testable import HXBuilder

let catalog = try! Catalog.bundled()

@MainActor func newEditor() -> Editor {
    let d = UserDefaults(suiteName: "hx-tests-\(UUID().uuidString)")!
    let e = Editor(catalog: catalog, defaults: d), u = UndoManager()
    e.undoManager = u
    keep.append(u)                                              // the editor holds it weakly, as it is the window's
    return e
}
@MainActor private var keep: [UndoManager] = []
private func place(_ path: Int, _ slot: Int) -> Preset.Place { .init(path: path, slot: slot) }

@MainActor @Suite struct EditorTests {
    private func step(_ e: Editor, _ work: () -> Void) { e.undoManager!.beginUndoGrouping(); work(); e.undoManager!.endUndoGrouping() }
    private func some(_ e: Editor, _ g: ModelGroup) -> EffectModel { e.lib.models.first { $0.group == g && $0.hasMono }! }

    @Test func undoAndRedo() {
        let e = newEditor()
        e.undoManager!.groupsByEvent = false                    // a test runs within one event
        let m = some(e, .delay), k = m.knobs.first { $0.kind == .decimal }!, start = e.preset
        #expect(e.firmware == .amps && !e.hasChanges)
        step(e) { e.put(m, at: place(0, 2)) }
        let placed = e.preset
        #expect(e.selection == .place(place(0, 2)) && e.hasChanges)
        step(e) {
            e.beginDrag()
            for x in 1...5 { e.set(.number(k.min.double + Double(x) / 10 * (k.max.double - k.min.double)), of: k, at: place(0, 2)) }
            e.endDrag("Change")
        }
        let turned = e.preset
        #expect(turned != placed)
        e.undoManager!.undo()
        #expect(e.preset == placed)                             // the whole drag at once
        e.undoManager!.undo()
        #expect(e.preset == start && !e.hasChanges)
        e.undoManager!.redo(); e.undoManager!.redo()
        #expect(e.preset == turned)
    }

    @Test func rulesAreToldNotBroken() {
        let e = newEditor(), cab = some(e, .cab)
        for i in 0..<3 { e.put(cab, at: place(0, i)) }
        #expect(e.preset.blocks.count == 2)
        #expect(e.message?.text.contains("cabs") == true)
    }

    @Test func pickingASnapshotIsNotAChange() {
        let e = newEditor()
        e.selectSnapshot(2)
        #expect(!e.hasChanges && !e.undoManager!.canUndo)
        e.put(some(e, .eq), at: place(0, 0))
        e.markSaved()
        e.selectSnapshot(0)
        #expect(!e.hasChanges)
    }

    @Test func snapshotsLeaveANewBlockAlone() throws {
        let e = newEditor(), at = place(0, 0)
        e.put(some(e, .delay), at: at)
        #expect(e.preset[at]?.snapshotBypass == false)
        e.toggle(at)
        #expect(e.preset[at]?.states == [false, false, false, false])
        let stored = try Preset.read(e.preset.build(on: PresetBlob(syntheticBase()), e.lib), name: "", e.lib).preset[at]
        #expect(stored?.snapshotBypass == false && stored?.states == [false, false, false, false])
        e.edit("") { $0.setSnapshotBypass(true, at: at) }
        e.toggle(at)
        #expect(e.preset[at]?.states == [true, false, false, false])
    }

    @Test func pasteLeavesTheSwitchesBehind() {
        let e = newEditor()
        e.put(some(e, .reverb), at: place(0, 0))
        e.edit("") { $0[place(0, 0)]?.footswitch = 3 }
        e.copy(place(0, 0)); e.paste(at: place(1, 4))
        #expect(e.preset[place(1, 4)]?.model == e.preset[place(0, 0)]?.model && e.preset[place(1, 4)]?.footswitch == nil)
        e.reset(place(0, 0))
        #expect(e.preset[place(0, 0)]?.footswitch == 3)
    }

    /// The unit runs what the person said, whatever the file was made for.
    @Test func aFileForAnotherBuildIsFittedToTheUnits() throws {
        let full = newEditor()
        full.firmware = .full
        let extra = full.lib.models.first { $0.addedBy == .full && $0.hasMono }!
        full.put(extra, at: place(0, 0)); full.put(some(full, .eq), at: place(0, 1))
        let e = newEditor()
        try e.open(file: full.fileData())
        #expect(e.firmware == .amps && e.preset.blocks.count == 1 && e.notKept.count == 1)
    }

    @Test func theDraftComesBack() throws {
        let file = URL.temporaryDirectory.appending(path: "hx-\(UUID()).json"), e = newEditor()
        defer { try? FileManager.default.removeItem(at: file) }
        let a = AppController(editor: e, unit: UnitLibrary(), draftFile: file)
        e.put(some(e, .delay), at: place(0, 0)); e.markSaved()
        e.put(some(e, .eq), at: place(0, 1))
        a.saveDraft(now: true)
        let b = AppController(editor: newEditor(), unit: UnitLibrary(), draftFile: file).editor
        #expect(b.preset == e.preset && b.hasChanges)
    }

    @Test func askingBeforeChangesAreLost() throws {
        let e = newEditor(), a = AppController(editor: e, unit: UnitLibrary())
        var asked = 0
        a.confirm = { _ in asked += 1; return false }
        a.new()
        #expect(asked == 0)
        e.put(some(e, .eq), at: place(0, 0))
        a.new()
        #expect(asked == 1 && e.preset.blocks.count == 1)
        a.confirm = { _ in true }
        a.new()
        #expect(e.preset.blocks.isEmpty)
    }

    @Test func helixFilesOpenAndAreLeftAlone() throws {
        let e = newEditor(), delay = e.lib.models.first { $0.group == .delay && $0.hasMono }!
        e.put(delay, at: place(0, 2))
        e.edit("") { try $0.add(CommandExample.all[0]) }
        let url = URL.temporaryDirectory.appending(path: "hx-\(UUID()).hlx"), data = try e.preset.helixFile(e.lib).data
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let a = AppController(editor: newEditor(), unit: UnitLibrary())
        a.open(file: url)
        #expect(a.editor.preset.blocks == e.preset.blocks && a.editor.preset.commands == e.preset.commands)
        #expect(a.file == nil && !a.editor.hasChanges && a.editor.notKept.isEmpty)      // Save asks for a file of the app's own
        // a command takes the switch from the block, and undo gives it back
        a.editor.undoManager!.groupsByEvent = false
        step(a.editor) { a.editor.edit("") { $0[place(0, 2)]!.footswitch = 6 } }
        step(a.editor) { a.editor.edit("") { try $0.setCommand(CommandKind[2], on: 11) } }
        #expect(a.editor.preset[place(0, 2)]!.footswitch == nil && a.editor.preset.command(on: 11) != nil)
        a.editor.undoManager!.undo()
        #expect(a.editor.preset[place(0, 2)]!.footswitch == 6 && a.editor.preset.command(on: 11) == nil)
    }

    @Test func dragsReadBack() {
        if case .block(let p)? = Dragged(Dragged.block(place(1, 8)).text) { #expect(p == place(1, 8)) } else { Issue.record("block") }
        if case .model(let id, let s)? = Dragged(Dragged.model("a:b", stereo: true).text) { #expect(id == "a:b" && s) } else { Issue.record("model") }
        for bad in ["", "hello", "hx-place:0:9", "hx-place:2:0", "hx-place:0:-1"] { #expect(Dragged(bad) == nil) }
    }

    @Test func everyGroupHasItsIcon() {
        for g in ModelGroup.allCases { #expect(NSImage(systemSymbolName: g.symbol, accessibilityDescription: nil) != nil, "\(g)") }
    }
}

/// The app on a made-up unit with presets in 1A and 1C, playing 1C.
@MainActor func start() async throws -> (AppController, FakeUnit, URL) {
    let u = FakeUnit(), base = try PresetBlob(syntheticBase()), lib = newEditor().lib
    for (i, g) in [(0, ModelGroup.eq), (2, .delay)] {
        var p = Preset(firmware: .amps)
        try p.place(.init(lib.models.first { $0.group == g && $0.hasMono }!), at: place(0, i), lib)
        u.presets[i] = ("Preset \(i)", try p.build(on: base, lib).bytes)
    }
    let folder = URL.temporaryDirectory.appending(path: "hx-\(UUID())")
    let a = AppController(editor: newEditor(), unit: UnitLibrary(unit: HXUnit { u }), replacedFolder: folder)
    await a.unit.read()
    return (a, u, folder)
}

/// Sending, from the app to a made-up unit.
@MainActor @Suite struct SendingTests {
    @Test func toAnEmptySlotAndBackToItsOwn() async throws {
        let (a, u, folder) = try await start(), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(a.unit.presets.count == 128 && a.suggestedSlot == 1)
        let original = u.presets[2]!.blob
        a.open(row: 2)
        #expect(a.suggestedSlot == 2)
        try await a.send(to: 126, loads: false)
        #expect(u.presets[126]!.blob == original && u.loaded == 2)              // unchanged: the same bytes
        #expect(a.openRow == 126 && e.preset.unitSlot == 126 && !e.hasChanges)
        #expect(!FileManager.default.fileExists(atPath: folder.path))           // nothing was replaced

        a.open(row: 2)
        e.toggle(place(0, 2)); e.edit("") { $0.name = "A/B: c" }
        #expect(e.hasChanges)
        try await a.send(to: 2, loads: true)
        #expect(!e.hasChanges && a.unit.loaded == 2 && u.presets[2]!.name == "A/B: c" && u.presets[2]!.blob != original)
        #expect(a.unit.presets[2].bytes == u.presets[2]!.blob && a.unit.presets[2].entry.name == "A/B: c")
        let copies = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let kept = try Backup.open(Data(contentsOf: try #require(copies.first))).presets
        #expect(copies.count == 1 && kept.map(\.bytes) == [original] && kept[0].slot == "1C" && kept[0].name == "Preset 2")
        #expect(u.problems == [])
    }

    @Test func aSlotSomebodyChangedIsLeftAlone() async throws {
        let (a, u, folder) = try await start()
        a.open(row: 0)
        u.presets[2]!.blob = u.presets[0]!.blob + [0]                           // on the unit, or with HX Edit
        await #expect(throws: USBError.changed("1C")) { try await a.send(to: 2, loads: true) }
        #expect(!u.requests.contains(8) && !FileManager.default.fileExists(atPath: folder.path) && a.unit.state == .idle && a.openRow == 0)
    }

    @Test func quittingWaitsForItToArrive() async throws {
        let (a, u, folder) = try await start()
        defer { try? FileManager.default.removeItem(at: folder) }
        a.open(row: 0)
        async let sent: Void = a.send(to: 126, loads: false)
        while a.unit.state != .sending { try await Task.sleep(for: .milliseconds(5)) }
        await a.unit.stop()
        #expect(u.presets[126]?.blob == u.presets[0]!.blob && u.requests.suffix(2) == [254, 4] && u.closed)
        try await sent
    }

    @Test func aDamagedSlotShowsAsItIs() async throws {
        let (a, u, folder) = try await start()
        defer { try? FileManager.default.removeItem(at: folder) }
        a.open(row: 0)
        u.scrambles = 3
        await #expect(throws: USBError.damaged("32C")) { try await a.send(to: 126, loads: true) }
        #expect(a.unit.presets[126].bytes == u.presets[126]!.blob && u.loaded == 2)
        a.open(row: 126)
        #expect(a.openRow == 0 && a.editor.message != nil)
        try await a.send(to: 126, loads: false)                                 // again, as the message says
        #expect(u.presets[126]!.blob == u.presets[0]!.blob)
    }
}

/// Editing what a made-up unit plays.
@MainActor @Suite struct LiveTests {
    private func wait(_ what: String, _ line: Int = #line, until done: () -> Bool) async throws {
        for _ in 0..<800 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done(), "\(what), line \(line)")
    }
    private func live() async throws -> (AppController, FakeUnit, URL) {
        let (a, u, folder) = try await start()
        await a.toggleLive()
        try await wait("live") { a.live.isInStep }
        return (a, u, folder)
    }
    private let delay = place(0, 2)                             // position 3
    private func knob(_ a: AppController) -> (Knob, Int) {
        let e = a.editor, k = e.model(at: delay)!.knobs.first { $0.kind == .decimal && $0.max == .number(1) }!
        return (k, e.lib.parameterIndex(k, of: e.preset[delay]!)!)
    }
    private func value(_ u: FakeUnit, _ i: Int) -> Double { try! PresetBlob(u.playingBytes).body()[0]![22]![3]![20]![11]![4]![i]!.number! }

    @Test func changesGoToTheUnitAndNothingIsStored() async throws {
        let (a, u, folder) = try await live(), e = a.editor, stored = u.presets[2]!.blob
        #expect(a.openRow == 2 && e.preset.blocks.count == 1 && !e.hasChanges && a.live.slot == 2)
        let (k, i) = knob(a)
        e.beginDrag()
        for x in 1...20 { e.set(.number(Double(x) / 40), of: k, at: delay) }
        e.endDrag("Turn")
        e.toggle(delay)
        try await wait("the unit has them") { value(u, i) == 0.5 && u.requests.contains(41) }
        #expect(a.live.isInStep && e.hasChanges && u.presets[2]!.blob == stored)
        await a.live.stop()
        #expect(u.requests.filter { $0 == 30 }.count < 20)      // only the latest of what waits
        #expect(u.closed && u.problems == [] && !a.live.isOn && !u.requests.contains(8) && !u.requests.contains(71))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func changesOnTheUnitShow() async throws {
        let (a, u, _) = try await live(), e = a.editor, (k, i) = knob(a)
        u.change([0, 22, 3, 20, 11, 4, i], to: .float(0.125))
        try await wait("the knob") { e.preset[delay]!.value(k).double == 0.125 }
        u.change([0, 22, 3, 20, 10], to: .bool(false))
        u.announce(49, .dict([98: .int(3), 59: .bool(false)]))
        try await wait("off") { !e.preset[delay]!.states[0] }
        #expect(a.live.isInStep && e.hasChanges)
        // it goes to another preset, and the editor after it
        u.loaded = 0; u.playing = nil
        u.announce(4, .dict([107: .int(0), 108: .int(0)]))
        try await wait("1A") { a.live.slot == 0 && a.openRow == 0 && e.preset.name == "Preset 0" }
        #expect(!e.hasChanges && a.live.isInStep)
        // and the other way round
        a.open(row: 2)
        try await wait("1C") { u.loaded == 2 && a.live.slot == 2 && a.openRow == 2 && e.preset.name == "Preset 2" }
        await a.live.stop()
        #expect(!u.requests.contains(30) && !u.requests.contains(41) && u.problems == [])      // nothing of it was sent back
    }

    @Test func theRestIsApplied() async throws {
        let (a, u, folder) = try await live(), e = a.editor, old = u.presets[2]!.blob
        defer { try? FileManager.default.removeItem(at: folder) }
        UserDefaults.standard.set(true, forKey: "appliesWithoutAsking")
        defer { UserDefaults.standard.removeObject(forKey: "appliesWithoutAsking") }
        e.put(e.lib.models.first { $0.group == .reverb && $0.hasMono }!, at: place(0, 4))
        #expect(a.live.waiting == "the blocks" && !a.live.isInStep)
        let (k, i) = knob(a)
        e.set(.number(0.25), of: k, at: delay)                  // what can go over still does
        try await wait("the knob") { value(u, i) == 0.25 }
        #expect(u.presets[2]!.blob == old)
        await a.apply()
        try await wait("applied") { a.live.isInStep }
        let now = try Preset.read(PresetBlob(u.presets[2]!.blob), name: "", e.lib).preset
        #expect(now.blocks == e.preset.blocks && now.split == 1 && now.merge == 10 && u.playing == nil && !e.hasChanges && a.live.slot == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
        // and it goes on live
        e.set(.number(0.75), of: k, at: delay)
        try await wait("live again") { value(u, i) == 0.75 }
        await a.saveLive()
        #expect(!e.hasChanges && u.requests.contains(71) && a.unit.presets[2].bytes == u.presets[2]!.blob)
        try await wait("live once more") { a.live.isInStep }
        await a.live.stop()
        #expect(u.problems == [])
    }

    @Test func anotherPresetIsntSentByItself() async throws {
        let (a, u, _) = try await live(), e = a.editor
        a.new()
        e.put(e.lib.models.first { $0.group == .eq && $0.hasMono }!, at: place(0, 0))
        #expect(a.live.isApart)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!u.requests.contains(30) && !u.requests.contains(41))
        a.live.readAgain()
        try await wait("the unit's") { a.live.isInStep && e.preset.name == "Preset 2" }
        // changed on both sides: nobody's is lost without asking
        e.remove(delay)
        u.change([0, 22, 3, 20, 10], to: .bool(false))
        try await wait("apart") { a.live.isApart }
        #expect(e.preset.blocks.isEmpty)
        await a.live.stop()
    }

    @Test func problemsAreTold() async throws {
        let (a, u, _) = try await live(), e = a.editor
        u.refusesChanges = true
        e.toggle(delay)
        try await wait("refused") { a.live.problem != nil }
        #expect(a.live.isOn)
        u.unplugAfter = 0
        try await wait("unplugged") { !a.live.isOn }
        #expect(a.live.problem?.contains("left USB") == true)
    }
}

/// One at a time: a window being drawn holds up the main thread, and with it another's mouse.
@Suite(.serialized) enum Windows {}

/// The mouse, on a window that shows for a moment.
extension Windows { @MainActor @Suite(.serialized) struct MouseTests {
    private struct Knob0: View {
        let editor: Editor, knob: Knob
        var body: some View {
            KnobControl(knob: knob, value: editor.preset[place(0, 0)]!.value(knob).double, stereo: false, color: .red,
                        set: { editor.set($0, of: knob, at: place(0, 0)) }, began: editor.beginDrag, ended: { editor.endDrag("Turn") })
        }
    }
    private func show(_ v: some View, _ width: CGFloat, _ height: CGFloat) async throws -> NSWindow {
        let w = NSWindow(contentRect: .init(x: 100, y: 100, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: v.frame(width: width, height: height))
        w.orderFrontRegardless()
        // until it answers to the mouse: other tests may keep the main thread busy
        for _ in 0..<100 where w.contentView!.hitTest(.init(x: width / 2, y: height / 2)) == nil || !w.isVisible { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(700))
        return w
    }
    /// `y` from the top, as SwiftUI counts.
    private func mouse(_ w: NSWindow, _ t: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1, _ keys: NSEvent.ModifierFlags = []) async throws {
        let h = w.contentView!.bounds.height
        w.sendEvent(NSEvent.mouseEvent(with: t, location: .init(x: x, y: h - y), modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!)
        try await Task.sleep(for: .milliseconds(30))
    }

    @Test func turningAKnob() async throws {
        let e = newEditor(), m = e.lib.models.first { $0.group == .distortion && $0.hasMono }!
        let k = m.knobs.first { $0.kind == .decimal && $0.min == .number(0) && $0.max == .number(1) }!
        e.put(m, at: place(0, 0))
        func value() -> Double { e.preset[place(0, 0)]!.value(k).double }
        let start = value(), w = try await show(Knob0(editor: e, knob: k), 100, 100)
        defer { w.close() }
        let way: CGFloat = start > 0.5 ? 1 : -1                 // towards the farther end
        func drag(_ keys: NSEvent.ModifierFlags) async throws {
            try await mouse(w, .leftMouseDown, 50, 50, clicks: 1, keys)
            for i in 1...4 { try await mouse(w, .leftMouseDragged, 50, 50 + way * 9 * CGFloat(i), clicks: 1, keys) }
            try await mouse(w, .leftMouseUp, 50, 50 + way * 36, clicks: 1, keys)
        }
        try await drag([])
        #expect(abs(abs(value() - start) - 36.0 / 180) < 0.001)
        #expect(e.undoManager!.undoActionName == "Turn")
        let turned = value()
        try await drag(.shift)
        #expect(abs(abs(value() - turned) - 36.0 / 800) < 0.001)
        try await mouse(w, .leftMouseDown, 50, 50, clicks: 2); try await mouse(w, .leftMouseUp, 50, 50, clicks: 2)
        #expect(value() == k.default.double)
    }

    @Test func pickingAPlace() async throws {
        let e = newEditor(), w = try await show(ChainView().environment(e), 880, 216)
        defer { w.close() }
        for p in [place(0, 3), place(1, 3), place(1, 0), place(0, 8)] {
            let x = 80 * (CGFloat(p.slot) + 1.5), y: CGFloat = p.path == 0 ? 62 : 158
            try await mouse(w, .leftMouseDown, x, y); try await mouse(w, .leftMouseUp, x, y)
            #expect(e.selection == .place(p))
        }
    }
}
}

/// With a real unit on USB and HX_UNIT set. It only reads.
@MainActor @Suite struct RealUnit {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HX_UNIT"] != nil)) func readsIt() async throws {
        let u = UnitLibrary()
        async let first: Void = u.read()
        while !u.isReading || u.state == .reading(0) { try await Task.sleep(for: .milliseconds(5)) }
        await u.stop()                                          // as quitting halfway does
        await first
        #expect(u.state == .idle && u.source == .none)
        await u.read()
        #expect(u.state == .idle && u.source == .unit && u.presets.count == 128 && u.loaded != nil && u.irs != nil)
        let e = newEditor()
        for p in u.presets { if let b = p.bytes { try e.open(b, name: p.entry.name, slot: p.id) } }
        print("unit: \(u.presets.filter { $0.bytes != nil }.count) presets, loaded \(u.loaded ?? -1), \(u.irs?.count ?? 0) IRs")
    }
}

/// Stores ONE preset on a real unit: HX_SEND_SLOT=32C, which has to be empty. It's 1A with one knob changed, and it isn't
/// loaded. Everything on the unit is read before and after: only that slot may have changed.
@MainActor @Suite struct SendsToRealUnit {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HX_SEND_SLOT"] != nil)) func sendsOne() async throws {
        let name = ProcessInfo.processInfo.environment["HX_SEND_SLOT"]!, slot = try #require((0..<128).first { PresetEntry.slot($0) == name })
        let folder = URL.temporaryDirectory.appending(path: "hx-\(UUID())")
        let a = AppController(editor: newEditor(), unit: UnitLibrary(), replacedFolder: folder), e = a.editor
        await a.unit.read()
        try #require(a.unit.source == .unit && a.unit.state == .idle)
        let before = a.unit.presets, playing = a.unit.loaded
        try #require(before[slot].bytes == nil, "\(name) isn't empty")
        a.open(row: 0)
        let at = try #require(e.selectedPlace), k = try #require(e.model(at: at)?.knobs.first { $0.kind == .decimal && $0.max.double == 1 })
        let old = e.preset[at]!.value(k).double, new = old > 0.5 ? old - 0.1 : old + 0.1
        e.edit("") { $0.name = "MAC APP TEST" }
        e.set(.number(new), of: k, at: at)
        let sending = e.preset
        try await a.send(to: slot, loads: false)
        await a.unit.read()
        try #require(a.unit.state == .idle)
        let after = a.unit.presets
        for (x, y) in zip(before, after) where x.id != slot { #expect(x == y, "\(x.entry.slot) changed") }
        #expect(after[slot].entry.name == "MAC APP TEST" && after[slot].bytes == e.preset.base?.bytes && a.unit.loaded == playing)
        var back = try Preset.read(PresetBlob(after[slot].bytes!), name: "MAC APP TEST", e.lib).preset
        back.base = sending.base; back.unitSlot = sending.unitSlot
        let there = back[at]!.value(k).double
        #expect(abs(there - new) < 1e-6)
        back[at]!.values[k.id] = sending[at]!.values[k.id]                      // the unit keeps 32 bits of it
        #expect(back == sending)
        print("unit: \(name) holds \(after[slot].bytes!.count) bytes, \(k.name) \(old) -> \(there); the other 127 as before; playing \(playing.map(PresetEntry.slot) ?? "?")")
    }
}

/// Edits a preset live on a real unit: HX_LIVE_SLOT=32C, which has to hold the test preset ("MAC APP TEST"). It loads it,
/// changes it, stores it, puts it back as it was, and goes back to what the unit was playing.
@MainActor @Suite struct LiveOnRealUnit {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HX_LIVE_SLOT"] != nil)) func editsOne() async throws {
        func wait(_ what: String, until done: () -> Bool) async throws {
            let start = ContinuousClock.now
            while !done(), .now - start < .seconds(12) { try await Task.sleep(for: .milliseconds(20)) }
            try #require(done(), "\(what)")
            print("live: \(what), \((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds])))")
        }
        let name = ProcessInfo.processInfo.environment["HX_LIVE_SLOT"]!, slot = try #require((0..<128).first { PresetEntry.slot($0) == name })
        let folder = URL.temporaryDirectory.appending(path: "hx-\(UUID())")
        let a = AppController(editor: newEditor(), unit: UnitLibrary(), replacedFolder: folder), e = a.editor
        await a.unit.read()
        try #require(a.unit.source == .unit && a.unit.state == .idle)
        let before = a.unit.presets, home = try #require(a.unit.loaded)
        try #require(before[slot].entry.name == "MAC APP TEST" && home != slot)
        UserDefaults.standard.set(true, forKey: "appliesWithoutAsking")
        defer { UserDefaults.standard.removeObject(forKey: "appliesWithoutAsking") }

        await a.toggleLive()
        try await wait("opened \(PresetEntry.slot(home))") { a.live.isInStep }
        guard !e.hasChanges else { await a.live.stop(); Issue.record("what the unit plays has changes that aren't stored"); return }
        var failure: Error?
        do {
            a.open(row: slot)
            try await wait("the unit went to \(name)") { a.live.isInStep && a.live.slot == slot }
            let at = try #require(e.selectedPlace), k = try #require(e.model(at: at)?.knobs.first { $0.kind == .decimal && $0.max.double == 1 })
            let original = e.preset, old = e.preset[at]!.value(k), wasOn = e.preset[at]!.states[e.preset.snapshot]
            func playing() async throws -> Preset { try Preset.read(running: PresetBlob(await HXUnit.shared.session { try $0.runningPreset() }), name: "", e.lib).preset }
            func check(_ p: Preset, _ v: Double, _ on: Bool, _ line: Int = #line) {
                #expect(abs(p[at]!.value(k).double - v) < 1e-6 && p[at]!.states[p.snapshot] == on, "line \(line): \(p[at]!.value(k)) \(p[at]!.states)")
            }

            e.beginDrag()
            for i in 0...30 { e.set(.number(0.2 + Double(i) / 100), of: k, at: at); try await Task.sleep(for: .milliseconds(16)) }
            e.endDrag("Turn")
            e.toggle(at)
            try await Task.sleep(for: .seconds(4))              // long enough to be read back
            #expect(a.live.isInStep && a.live.problem == nil)
            await a.live.stop()
            check(try await playing(), 0.5, !wasOn)
            #expect(try await HXUnit.shared.session { try $0.preset(at: slot) } == before[slot].bytes)
            print("live: knob and on/off are on the unit, \(name) as it was")

            a.live.start()
            try await wait("opened again") { a.live.isInStep }
            check(e.preset, 0.5, !wasOn)
            #expect(e.hasChanges)
            await a.saveLive()
            #expect(!e.hasChanges, "\(e.message?.text ?? "")")
            check(try Preset.read(PresetBlob(a.unit.presets[slot].bytes!), name: "", e.lib).preset, 0.5, !wasOn)
            try await wait("saved, and live again") { a.live.isInStep }

            let free = try #require(e.preset.places.first { p in p.path == 0 && e.preset[p] == nil && e.preset[place(1, p.slot)] == nil })
            e.put(e.lib.models.first { $0.name == "Simple EQ" }!, at: free)
            #expect(a.live.waiting == "the blocks", "\(e.message?.text ?? "")")
            await a.apply()
            #expect(e.message?.text == "Stored in \(name), and playing.")
            try await wait("a block more, applied") { a.live.isInStep }
            #expect(e.preset.blocks.count == original.blocks.count + 1)

            e.remove(free); e.set(old, of: k, at: at)
            if e.preset[at]!.states[e.preset.snapshot] != wasOn { e.toggle(at) }
            await a.apply()
            try await wait("put back") { a.live.isInStep }
            var back = e.preset
            back.base = original.base; back.unitSlot = original.unitSlot
            var expected = original
            #expect(back.differences(from: &expected, e.lib).isEmpty)
        } catch { failure = error }
        if !a.live.isOn { a.live.start(); try? await wait("opened to go back") { a.live.isInStep } }
        a.editor.markSaved()
        a.live.load(home)
        try? await wait("back on \(PresetEntry.slot(home))") { a.live.slot == home && a.live.isInStep }
        await a.live.stop()
        await a.unit.read()
        let after = a.unit.presets
        for (x, y) in zip(before, after) where x.id != slot { #expect(x == y, "\(x.entry.slot) changed") }
        #expect(a.unit.loaded == home && after[slot].entry.name == "MAC APP TEST")
        print("live: the other 127 as before; playing \(a.unit.loaded.map(PresetEntry.slot) ?? "?")")
        if let failure { throw failure }
    }
}

/// Pictures of the window, which shows for a moment: HX_PICTURES=folder, with HX_BACKUP for real presets.
extension Windows { @MainActor @Suite(.serialized) struct Pictures {
    /// Drawing the view into a bitmap leaves out lists and materials. A process may take a picture of its own windows,
    /// but Swift no longer offers the call.
    private func picture(of w: NSWindow) -> CGImage? {
        typealias Call = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(f, to: Call.self)(.null, 8, UInt32(w.windowNumber), 1 | 16)?.takeRetainedValue()
    }
    private nonisolated static let env = ProcessInfo.processInfo.environment

    @Test(.enabled(if: env["HX_PICTURES"] != nil)) func draw() async throws {
        let dir = URL(filePath: Self.env["HX_PICTURES"]!)
        for (name, dark, setUp) in [
            ("dark", true, { a in if let r = a.unit.presets.first?.id { a.open(row: r) } }),
            ("light", false, { a in a.open(row: 8); a.editor.selection = .merge }),
            ("notice", true, { a in a.open(row: 10); a.editor.selection = .place(place(0, 8)) }),
            ("empty", false, { a in a.new() }),
            ("live", true, { a in a.editor.put(a.editor.lib.models.first { $0.group == .amp }!, at: place(0, 5)) }),
            ("commands", true, { a in
                a.showsCommands = true
                a.editor.edit("") { try $0.add(CommandExample.all[0]); try $0.setCommand(CommandKind[18], on: 0) }
            }),
        ] as [(String, Bool, (AppController) -> Void)] {
            var a = AppController(editor: newEditor(), unit: UnitLibrary())
            if name == "live" {
                a = try await start().0
                a.live.start()
                for _ in 0..<300 where !a.live.isInStep { try await Task.sleep(for: .milliseconds(20)) }
            }
            if name != "empty", name != "live", let b = Self.env["HX_BACKUP"] { try a.unit.open(backup: Data(contentsOf: URL(filePath: b)), name: "Backup") }
            setUp(a)
            let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 1320, height: 860), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            w.contentView = NSHostingView(rootView: MainView().environment(a).environment(a.editor).environment(a.unit))
            w.setContentSize(.init(width: 1320, height: 860))
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(2))
            let rep = NSBitmapImageRep(cgImage: try #require(picture(of: w)))
            try rep.representation(using: .png, properties: [:])!.write(to: dir.appending(path: "\(name).png"))
            if name == "notice" {
                let s = NSWindow(contentRect: .init(x: 0, y: 0, width: 460, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
                s.isReleasedWhenClosed = false
                a.editor.toggle(place(0, 2))
                s.contentView = NSHostingView(rootView: SendView().environment(a).environment(a.editor).environment(a.unit))
                s.orderFrontRegardless()
                try await Task.sleep(for: .seconds(1))
                try NSBitmapImageRep(cgImage: try #require(picture(of: s))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: "send.png"))
                s.close()
            }
            w.close()
            await a.live.stop()
        }
        for signedIn in [false, true] {
            let t = try await ToneSetUp(signedIn: signedIn)
            if signedIn {
                // names as long as real ones
                t.answers["/models"]!.1 = t.answers["/models"]!.1.replacing("Clean", with: "Fender Twin Reverb Clean - SM57 KSM137").replacing("Crunch", with: "Fender Twin Reverb Crunch - SM57 KSM137")
                await t.tones.start(); await t.tones.open(7)
                await t.tones.audition(t.tones.captures![0]); await t.tones.audition(t.tones.captures![1])
            }
            let w = NSWindow(contentRect: .init(x: 0, y: 0, width: ToneWindow.size.width, height: ToneWindow.size.height), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ToneWindow().environment(t.tones).environment(t.app.unit))
            w.setContentSize(ToneWindow.size)
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(1.5))
            try NSBitmapImageRep(cgImage: try #require(picture(of: w))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: signedIn ? "tones.png" : "welcome.png"))
            w.close()
        }
    }
}}

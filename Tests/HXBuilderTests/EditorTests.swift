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
func place(_ path: Int, _ slot: Int) -> Preset.Place { .init(path: path, slot: slot) }

@MainActor @Suite struct EditorTests {
    private func step(_ e: Editor, _ work: () -> Void) { e.undoManager!.beginUndoGrouping(); work(); e.undoManager!.endUndoGrouping() }
    private func some(_ e: Editor, _ g: ModelGroup) -> EffectModel { e.lib.models.first { $0.group == g && $0.hasMono }! }

    @Test func remembersNamesAndPictures() {
        let e = newEditor()
        #expect(e.realNames && e.realPictures)
        e.realPictures = false
        let again = Editor(catalog: catalog, defaults: e.defaults)
        #expect(again.realNames && !again.realPictures && !again.hasChanges)
    }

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
        a.confirm = { _ in asked += 1; return .stay }
        a.new()
        #expect(asked == 0)
        e.put(some(e, .eq), at: place(0, 0))
        a.new()
        #expect(asked == 1 && e.preset.blocks.count == 1)
        a.confirm = { _ in .discard }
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
        let f = UUID()
        if case .favorite(let id)? = Dragged(Dragged.favorite(f).text) { #expect(id == f) } else { Issue.record("favorite") }
        for bad in ["", "hello", "hx-favorite:0:x", "hx-place:0:9", "hx-place:2:0", "hx-place:0:-1"] { #expect(Dragged(bad) == nil) }
    }

    @Test func favorites() throws {
        let file = URL.temporaryDirectory.appending(path: "hx-\(UUID()).json"), e = newEditor(), at = place(0, 0)
        defer { try? FileManager.default.removeItem(at: file) }
        let m = some(e, .delay), k = m.knobs.filter { $0.kind == .decimal }
        e.put(m, at: at)
        e.set(k[0].max, of: k[0], at: at)
        e.edit("") {
            $0.setSnapshotBypass(true, at: at); $0[at]!.footswitch = 3
            $0.setController(.exp1, of: k[1], at: at, e.lib)
        }
        e.selectSnapshot(1)
        e.toggle(at)
        e.set(k[0].min, of: k[0], at: at)                       // a value of its own in this snapshot
        let list = Favorites(file: file, library: e.library)
        try list.add(e.preset[at]!, as: " Mine ", snapshot: 1, firmware: e.firmware)
        try list.add(e.preset[at]!, as: "Other", snapshot: 0, firmware: e.firmware)

        // read back from the file, and put in another preset
        let again = Favorites(file: file, library: e.library), other = newEditor(), mine = try #require(again.named("mine"))
        #expect(again.items == list.items && again.items.map(\.name) == ["Mine", "Other"])
        other.put(mine, at: place(1, 4))
        let b = try #require(other.preset[place(1, 4)])
        #expect(other.selection == .place(place(1, 4)) && b.states == [false, false, false, false] && !b.snapshotBypass && b.footswitch == 3)
        #expect(b.value(k[0]) == k[0].min && b.controllers[k[0].id] == nil && b.controllers[k[1].id] == e.preset[at]!.controllers[k[1].id])
        #expect(other.message == nil)
        other.put(mine, at: place(0, 0))                        // FS3 is the first one's now
        #expect(other.preset[place(0, 0)]?.model == m.id && other.preset[place(0, 0)]?.footswitch == nil && other.message?.text.contains("FS3") == true)
        other.put(mine, at: place(1, 4))                        // in its own place it isn't
        #expect(other.preset[place(1, 4)]?.footswitch == 3)

        // the same name replaces; another's can't be taken
        try again.add(e.preset[at]!, as: "MINE", snapshot: 0, firmware: e.firmware)
        #expect(again.items.count == 2 && again.named("Mine")?.id == mine.id && again.named("Mine")?.block.states == [true, true, true, true])
        #expect(throws: Favorites.Failure.self) { try again.rename(mine.id, to: "other") }
        try again.rename(mine.id, to: "Lead")
        try again.remove(again.named("Other")!.id)
        #expect(Favorites(file: file, library: e.library).items.map(\.name) == ["Lead"])

        // a file that can't be read isn't written over
        try Data("junk".utf8).write(to: file)
        let damaged = Favorites(file: file, library: e.library)
        #expect(throws: Favorites.Failure.self) { try damaged.add(e.preset[at]!, as: "New", snapshot: 0, firmware: e.firmware) }
        #expect(try Data(contentsOf: file) == Data("junk".utf8) && damaged.items.isEmpty)
    }

    /// The preset is stored with the switch off, so the knob goes with the value it has then.
    @Test func aKnobOnAFootswitch() {
        let e = newEditor(), at = place(0, 0), m = some(e, .delay), k = m.knobs.first { $0.id == "Mix" }!
        func ends() -> [KnobValue] { if case .range(.fs2, let lo, let hi, _)? = e.preset[at]!.controllers[k.id] { [lo, hi] } else { [] } }
        e.put(m, at: at)
        e.selectSnapshot(1)
        e.edit("") { $0.setSwitch(2, of: k, at: at, e.lib) }
        #expect(ends() == [k.default, k.max] && e.preset[at]!.value(k) == k.default)
        e.set(.number(0.25), of: k, at: at)
        #expect(ends() == [.number(0.25), k.max] && e.preset[at]!.value(k) == .number(0.25) && e.message == nil)
        e.edit("") { $0.setSwitchValue(.number(0.75), pressed: true, of: k, at: at) }
        defer {
            // the ninth thing on a switch doesn't go in
            let knobs = e.lib.models.first { m in m.hasMono && m.knobs.filter { !$0.stereoOnly && e.preset.takesController($0, of: Preset.Block(m), e.lib) }.count > 8 }!
            e.put(knobs, at: place(0, 1))
            for k in knobs.knobs.filter({ !$0.stereoOnly && e.preset.takesController($0, of: Preset.Block(knobs), e.lib) }) { e.edit("") { $0.setSwitch(5, of: k, at: place(0, 1), e.lib) } }
            #expect(e.preset.switchUses(5) == Preset.switchLimit && e.message?.text.contains("FS5") == true && e.preset.problems(e.lib).isEmpty)
            #expect(throws: Never.self) { try e.preset.build(on: PresetBlob(syntheticBase()), e.lib) }
            var over = e.preset
            over[place(0, 0)]!.footswitch = 5
            #expect(over.problems(e.lib).count == 1)
            #expect(throws: PresetError.self) { try over.build(on: PresetBlob(syntheticBase()), e.lib) }
        }
        #expect(ends() == [.number(0.25), .number(0.75)] && e.preset[at]!.value(k) == .number(0.25))
    }

    /// One the unit's firmware doesn't have says so, and changes nothing.
    @Test func aFavoriteOfAnotherBuild() throws {
        let full = newEditor(), e = newEditor()
        full.firmware = .full
        full.put(full.lib.models.first { $0.addedBy == .full && $0.hasMono }!, at: place(0, 0))
        let list = Favorites(library: e.library)
        try list.add(full.preset[place(0, 0)]!, as: "Extra", snapshot: 0, firmware: .full)
        e.put(list.items[0], at: place(0, 0))
        #expect(e.preset.blocks.isEmpty && e.message != nil && !e.hasChanges)
    }

    @Test func everyGroupHasItsIcon() {
        for g in ModelGroup.allCases { #expect(NSImage(systemSymbolName: g.symbol, accessibilityDescription: nil) != nil, "\(g)") }
    }
}

/// The app on a made-up unit with presets in 1A and 1C, playing 1C.
/// `isLive`: live editing goes on by itself, as in the app.
@MainActor func start(isLive: Bool = false) async throws -> (AppController, FakeUnit, URL) {
    let u = FakeUnit(), base = try PresetBlob(syntheticBase()), lib = newEditor().lib
    for (i, g) in [(0, ModelGroup.eq), (2, .delay)] {
        var p = Preset(firmware: .amps)
        try p.place(.init(lib.models.first { $0.group == g && $0.hasMono }!), at: place(0, i), lib)
        u.presets[i] = ("Preset \(i)", try p.build(on: base, lib).bytes)
    }
    let folder = URL.temporaryDirectory.appending(path: "hx-\(UUID())")
    let a = AppController(editor: newEditor(), unit: UnitLibrary(unit: HXUnit { u }), replacedFolder: folder)
    a.staysLive = isLive
    a.confirmApplying = { _ in true }                           // a real dialog would wait forever
    a.confirmReplacing = { _, _, _ in true }
    a.confirm = { _ in .discard }
    await a.unit.read()
    a.unitRuns(.amps); a.showsFirmware = false
    return (a, u, folder)
}

/// Sending, from the app to a made-up unit.
@MainActor @Suite struct SendingTests {
    /// Nothing goes to a unit before the person says what it runs, and each unit is asked about once.
    @Test func asksForTheFirmwareOfEachUnit() async throws {
        final class Plugged: @unchecked Sendable { var serial: Result<String, USBError> = .success("A") }
        let plugged = Plugged(), (made, u, folder) = try await start()
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = newEditor()
        func app() -> AppController {
            let a = AppController(editor: Editor(catalog: catalog, defaults: e.defaults), unit: UnitLibrary(unit: HXUnit(connect: { u }, identify: { try plugged.serial.get() })), replacedFolder: folder)
            a.staysLive = false
            return a
        }
        _ = made
        var a = app()
        #expect(a.unit.look() && a.showsFirmware && a.unitFirmware == nil)
        await a.unit.read()
        a.showsFirmware = false
        a.askWhereToSend()
        #expect(a.showsFirmware && !a.showsSending)
        a.showsFirmware = false
        await a.toggleLive()
        #expect(a.showsFirmware && !a.live.isOn)
        let writes = { u.requests.filter { [8, 20, 71, 255].contains($0) } }
        await #expect(throws: USBError.self) { try await a.send(to: 126, loads: true) }
        #expect(writes() == [])

        a.unitRuns(.stock)
        #expect(a.editor.firmware == .stock && a.firmwareProblem == nil)
        // the same unit again, in another launch
        a = app()
        a.unit.look()
        #expect(a.unitFirmware == .stock && a.editor.firmware == .stock && !a.showsFirmware && !a.unit.look())
        // a preset for another firmware doesn't go
        await a.unit.read()
        a.editor.firmware = .amps
        await #expect(throws: USBError.self) { try await a.send(to: 126, loads: true) }
        a.unitRuns(.stock)
        // another unit in its place, before the app has noticed
        plugged.serial = .success("B")
        await #expect(throws: USBError.self) { try await a.send(to: 126, loads: true) }
        #expect(writes() == [] && a.unit.look() && a.unitFirmware == nil && a.showsFirmware)
        // units without a number are asked about every time
        plugged.serial = .success("")
        a.showsFirmware = false
        #expect(a.unit.look() && a.showsFirmware)
        a.unitRuns(.amps)
        a = app()
        a.unit.look()
        #expect(a.unitFirmware == nil && a.showsFirmware)
        // another model
        plugged.serial = .failure(.otherModel("HX Stomp"))
        #expect(!a.unit.look() && a.unit.otherModel == "HX Stomp" && !a.unit.isConnected && !a.canSend && a.unit.serial == nil)
    }
    @Test func changesTheUnitsLevels() async throws {
        let (a, u, folder) = try await start()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await a.unit.readLevels()
        #expect(a.unit.levels == [.inputLevel: false, .outputLevel: true, .sendReturn1: false, .sendReturn2: true])
        // changed on the unit meanwhile
        u.settings[2] = .bool(true)
        try await a.unit.set(.inputLevel, line: true)
        #expect(a.unit.levels == [.inputLevel: true, .outputLevel: true, .sendReturn1: true, .sendReturn2: true] && u.settings[80] == .bool(true))
        u.refusesChanges = true
        await #expect(throws: USBError.self) { try await a.unit.set(.outputLevel, line: false) }
        #expect(a.unit.levels?[.outputLevel] == true && u.settings[0] == .bool(true) && a.unit.state == .idle && u.problems == [])
    }
    @Test func changesALevelWhileLive() async throws {
        let (a, u, folder) = try await start()
        defer { try? FileManager.default.removeItem(at: folder) }
        func inStep() async throws { for _ in 0..<600 where !a.live.isInStep { try await Task.sleep(for: .milliseconds(20)) } }
        a.live.start()
        try await inStep()
        try await a.unit.set(.sendReturn1, line: true)
        #expect(u.settings[2] == .bool(true))
        try await inStep()
        #expect(a.live.isInStep && u.problems == [])
        await a.live.stop()
    }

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
        #expect(a.live.isInStep && e.hasChanges && u.presets[2]!.blob == stored && a.isUnsaved(row: 2) && !a.isUnsaved(row: 0))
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
        #expect(!e.hasChanges && a.live.isInStep && !a.isUnsaved(row: 2))
        // and the other way round
        a.open(row: 2)
        try await wait("1C") { u.loaded == 2 && a.live.slot == 2 && a.openRow == 2 && e.preset.name == "Preset 2" }
        await a.live.stop()
        #expect(!u.requests.contains(30) && !u.requests.contains(41) && u.problems == [])      // nothing of it was sent back
    }

    /// A whammy that EXP 1 moves, and turns on as it leaves the heel, wherever the pedal is while it's set up, applied and saved.
    @Test(arguments: [0.0, 0.8]) func aBlockOnAPedal(_ start: Double) async throws {
        let (a, u, folder) = try await live(), e = a.editor, at = place(0, 4)
        defer { try? FileManager.default.removeItem(at: folder) }
        a.confirmApplying = { _ in true }
        u.pedal = start
        let whammy = e.lib.models.first { $0.monoName == "HD2_PitchPitchWhamMono" }!, k = whammy.knobs.first { $0.id == "Pedal" }!
        func plays() throws -> Bool { try PresetBlob(u.playingBytes).body()[0]![22]![5]![20]![10] == .bool(true) }
        /// On only as it's pushed; the editor shows it, and none of it is a change.
        func check(_ what: String, pushed: Bool, unsaved: Bool = false) async throws {
            for x in [0.9, 0.02, 1, 0] {
                u.pedal = x
                #expect(try plays() == ((x > 0.05) == pushed), "\(what) at \(x)")
                try await wait("\(what), \(x) shown") { abs(e.preset[at]!.value(k).double - x) < 0.001 && e.preset[at]!.states[0] == ((x > 0.05) == pushed) }
                #expect(e.hasChanges == unsaved && a.live.isInStep && e.preset[at]!.playsPushed(in: 0) == pushed, "\(what) at \(x)")
            }
        }
        e.put(whammy, at: at)
        e.edit("") { $0.setController(.exp1, of: k, at: at, e.lib) }
        e.edit("") { $0.setPedal(.exp1, at: at) }
        #expect(e.preset[at]!.states == [false, false, false, false] && e.preset[at]!.playsPushed(in: 0) == true)
        // once the unit has it, with the pedal where it was
        try await wait("there") { a.live.isInStep && abs(e.preset[at]!.value(k).double - start) < 0.001 && u.requests.contains(21) }
        try await Task.sleep(for: .seconds(2))                  // long enough for something to be sent back
        #expect(try plays() == (start > 0.05))
        #expect(e.hasChanges && !u.requests.contains(8))
        try await check("live", pushed: true, unsaved: true)

        // the other way round and back, live, with the pedal at either end
        for (x, pushed) in [(0.7, false), (0.0, true), (0.0, false), (0.7, true)] {
            u.pedal = x
            try await wait("the pedal") { abs(e.preset[at]!.value(k).double - x) < 0.001 }
            e.edit("") { $0.setPlaysPushed(pushed, at: at) }
            #expect(a.live.isLive)
            try await wait("sent") { (try? plays()) == ((x > 0.05) == pushed) }
            try await Task.sleep(for: .milliseconds(300))
        }
        u.pedal = 0.6                                           // saved while it's pushed
        try await wait("pushed") { abs(e.preset[at]!.value(k).double - 0.6) < 0.001 }
        e.set(.number(0.5), of: whammy.knobs.first { $0.id == "Mix" }!, at: at)
        try await Task.sleep(for: .milliseconds(500))
        await a.saveLive()
        try await wait("saved") { a.live.isInStep && !e.hasChanges }
        try await check("saved", pushed: true)
        await a.live.stop()
        let stored = try Preset.read(PresetBlob(u.presets[2]!.blob), name: "", e.lib).preset
        #expect(stored[at]!.playsPushed(in: 0) == true && u.problems == [])
    }

    /// What has no request of its own goes over with the whole preset, and isn't stored until it's saved.
    @Test func theRestGoesOver() async throws {
        let (a, u, folder) = try await live(), e = a.editor, old = u.presets[2]!.blob
        defer { try? FileManager.default.removeItem(at: folder) }
        a.confirmApplying = { _ in Issue.record("asked to apply"); return false }
        func plays() -> Preset { try! Preset.read(running: PresetBlob(u.playingBytes), name: "", e.lib).preset }
        func sent() -> Int { u.requests.filter { $0 == 21 }.count }
        e.put(e.lib.models.first { $0.group == .reverb && $0.hasMono }!, at: place(0, 4))
        #expect(a.live.isPending && a.live.isLive && !a.live.isInStep)
        let (k, i) = knob(a)
        e.set(.number(0.25), of: k, at: delay)
        try await wait("the block and the knob") { a.live.isInStep && value(u, i) == 0.25 && plays().blocks.count == 2 }
        // a switch, its label, a pedal, the routing: as many changes as come together are sent once
        try await Task.sleep(for: .milliseconds(200))
        let n = sent()
        e.edit("") { $0[delay]!.footswitch = 4; $0.switches[3].label = "Echo" }
        e.edit("") { $0.setController(.exp1, of: k, at: delay, e.lib) }
        e.move(place(0, 4), to: place(1, 5))
        try await wait("the rest") { plays()[place(1, 5)] != nil && plays().switches[3].label == "Echo" && plays()[delay]!.footswitch == 4 }
        #expect(sent() == n + 1 && e.hasChanges && u.presets[2]!.blob == old)
        // nothing moves it back
        let mine = e.preset.blocks
        try await Task.sleep(for: .seconds(3))
        #expect(e.preset.blocks == mine && a.live.isInStep && sent() == n + 1)
        // the last block can go, and come back
        for p in e.preset.places where e.preset[p] != nil { e.remove(p) }
        try await wait("empty") { plays().blocks.isEmpty && a.live.isInStep }
        e.put(e.lib.models.first { $0.group == .delay && $0.hasMono }!, at: delay)
        e.put(e.lib.models.first { $0.group == .reverb && $0.hasMono }!, at: place(0, 4))
        await a.save()                                          // at once: it waits until the unit has them
        #expect(!e.hasChanges && a.live.problem == nil)
        let now = try Preset.read(PresetBlob(u.presets[2]!.blob), name: "", e.lib).preset
        #expect(now.blocks.count == 2 && now.blocks == e.preset.blocks && now.merge > now.split && !u.requests.contains(8) && a.live.slot == 2)
        try await wait("live after saving") { a.live.isInStep }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
        // and it goes on live
        let (k2, i2) = knob(a)
        e.set(.number(0.75), of: k2, at: delay)
        try await wait("live again") { value(u, i2) == 0.75 }
        await a.saveLive()
        #expect(!e.hasChanges && u.requests.contains(71) && a.unit.presets[2].bytes == u.presets[2]!.blob)
        try await wait("live once more") { a.live.isInStep }
        await a.live.stop()
        #expect(u.problems == [])
    }

    /// What was read before an edit, and gets here after it has gone over, doesn't undo it.
    @Test func anOldReadingDoesntUndoAnEdit() async throws {
        let (a, u, _) = try await live(), e = a.editor, (k, i) = knob(a), was = value(u, i), new = was > 0.5 ? 0.125 : 0.875
        var shown: [Bool] = []
        let followed = a.live.followed
        a.live.followed = { s in followed(s); shown.append(e.preset[delay]!.value(k) == .number(new)) }
        // the main thread is kept busy: the unit is read with another change, then the edit goes over
        func busy() {
            u.change([0, 22, 3, 20, 10], to: .bool(false))
            Thread.sleep(forTimeInterval: 1.5)
            e.set(.number(new), of: k, at: delay)
            Thread.sleep(forTimeInterval: 1.8)
        }
        busy()
        try await wait("both changes") { a.live.isInStep && e.preset[delay]?.states.first == false && e.preset[delay]!.value(k) == .number(new) }
        #expect(value(u, i) == new && !shown.isEmpty && !shown.contains(false), "\(shown)")
        await a.live.stop()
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
        try fill(e)
        try await wait("too much") { a.live.waiting != nil }
        let mine = e.preset.blocks
        u.loaded = 0; u.playing = nil
        u.announce(4, .dict([107: .int(0), 108: .int(0)]))
        try await wait("apart") { a.live.isApart && a.live.slot == 0 }
        #expect(e.preset.blocks == mine && a.live.home == 2 && !u.requests.contains(21))
        await a.live.stop()
    }
    /// More than the unit's DSP takes.
    private func fill(_ e: Editor) throws {
        let m = e.lib.models.filter { $0.hasMono && !$0.isAmp && !$0.isCab }.max { $0.load(stereo: false) < $1.load(stereo: false) }!
        for s in [0, 1, 3, 4, 5, 6, 7] { e.edit("") { $0[place(0, s)] = .init(m) } }
        try #require(e.preset.load(e.lib).total > 100)
    }

    /// Something the unit can't play doesn't cut off the rest: not after a pause, nor when a knob or a block is changed on the unit.
    @Test func goesOnWithSomethingTheUnitCantPlay() async throws {
        let (a, u, _) = try await live(), e = a.editor, (k, i) = knob(a), other = place(0, 4)
        try fill(e)
        try await wait("too much") { a.live.waiting?.contains("DSP") == true }
        try await a.unit.readLevels()                           // a pause, and an edit during the next one
        try await Task.sleep(for: .milliseconds(2500))
        #expect(!a.live.isApart && a.live.waiting != nil)
        async let pause: () = a.unit.readLevels()
        try await wait("paused") { a.unit.isBusy }
        e.set(.number(0.25), of: k, at: delay)
        try await pause
        try await wait("the knob") { value(u, i) == 0.25 }
        e.toggle(delay)
        try await wait("off") { u.requests.contains(41) }
        #expect(!a.live.isApart)
        // on the unit
        try await Task.sleep(for: .seconds(2))
        u.change([0, 22, 3, 20, 10], to: .bool(true))
        u.change([0, 22, 3, 20, 11, 4, i], to: .float(0.75))
        u.announce(49, .dict([98: .int(3), 59: .bool(true)]))
        try await wait("shown") { e.preset[delay]!.states[0] && e.preset[delay]!.value(k).double == 0.75 }
        #expect(!a.live.isApart && a.live.waiting != nil && e.preset[other] != nil && e.preset.blocks.count == 8)
        e.toggle(delay)
        try await wait("off again") { u.requests.filter { $0 == 41 }.count == 2 }
        #expect(!u.requests.contains(21))
        // once it fits, it goes over
        for s in [0, 1, 3, 5, 6, 7] { e.remove(place(0, s)) }
        try await wait("fits") { a.live.isInStep && u.requests.contains(21) }
        await a.live.stop()
        #expect(u.problems == [] && !u.requests.contains(8))
    }

    /// Snapshots, picked and named in the app, or picked on the unit.
    @Test func snapshotsGoOver() async throws {
        let (a, u, _) = try await live(), e = a.editor, (k, i) = knob(a)
        func isOn() -> Bool { try! PresetBlob(u.playingBytes).body()[0]![22]![3]![20]![10] == .bool(true) }
        func snapshot() -> Int { try! PresetBlob(u.playingBytes).body()[10]![6]!.int! }
        e.edit("") { $0.setSnapshotBypass(true, at: delay); $0.setController(.snapshots, of: k, at: delay, e.lib) }
        try await wait("set up") { a.live.isInStep && u.requests.contains(21) }
        let whole = u.requests.filter { $0 == 21 }.count, first = e.preset[delay]!.value(k).double
        e.selectSnapshot(1)
        #expect(a.live.isInStep)
        e.toggle(delay); e.set(.number(0.25), of: k, at: delay)
        try await wait("in the second") { snapshot() == 1 && !isOn() && value(u, i) == 0.25 }
        e.selectSnapshot(0)
        try await wait("the first again") { snapshot() == 0 && isOn() && abs(value(u, i) - first) < 1e-6 }
        e.edit("") { $0.snapshotNames[1] = "SOLO" }
        try await wait("its name") { u.requests.contains(89) }
        try await Task.sleep(for: .seconds(2))
        u.goTo(snapshot: 1)
        try await wait("shown") { e.preset.snapshot == 1 && e.preset[delay]!.value(k).double == 0.25 && !e.preset[delay]!.states[1] }
        #expect(a.live.isInStep && e.preset.snapshotNames[1] == "SOLO" && e.preset[delay]!.states[0] && u.requests.filter { $0 == 21 }.count == whole)
        await a.live.stop()
        #expect(u.problems == [] && !u.requests.contains(8))
    }

    /// Turned off and on again, or on another preset, the unit gets back what wasn't saved.
    @Test func takesUpWhereItWas() async throws {
        let (a, u, _) = try await start(isLive: true), e = a.editor
        try await wait("live") { a.live.isInStep }
        e.put(e.lib.models.first { $0.group == .reverb && $0.hasMono }!, at: place(0, 4))
        try await wait("there") { a.live.isInStep && u.requests.contains(21) }
        let mine = e.preset.blocks
        func plays() -> Int { try! Preset.read(running: PresetBlob(u.playingBytes), name: "", e.lib).preset.blocks.count }
        await a.live.stop()
        u.playing = nil
        #expect(plays() == 1)
        await a.readUnit()
        try await wait("again") { a.live.isInStep && plays() == 2 }
        #expect(e.preset.blocks == mine && e.hasChanges)
        // on another one, it's for the person to say
        await a.live.stop()
        u.playing = nil; u.loaded = 0
        await a.readUnit()
        try await wait("apart") { a.live.isApart }
        #expect(a.live.home == 2 && u.loaded == 0 && plays() == 1 && e.preset.blocks == mine)
        a.live.goHome()
        try await wait("back") { a.live.isInStep && u.loaded == 2 && plays() == 2 }
        #expect(e.preset.blocks == mine && e.hasChanges && a.openRow == 2 && !u.requests.contains(8) && !u.requests.contains(71))
        await a.live.stop()
        #expect(u.problems == [])
    }

    private let writes = [8, 20, 21, 30, 41, 71, 88, 89, 255]
    @Test func goesOnByItself() async throws {
        let (a, u, folder) = try await start(isLive: true), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        try await wait("live") { a.live.isInStep }
        #expect(a.openRow == 2 && e.preset.name == "Preset 2" && !e.hasChanges && !u.requests.contains(where: writes.contains))
        // while the unit is read it's paused, which is nothing to apply
        async let levels: () = a.unit.readLevels()
        try await wait("paused") { a.live.isPaused }
        #expect(!a.live.isInStep && !a.live.isApart && a.live.waiting == nil)
        try await levels
        try await wait("live after it") { a.live.isInStep && !a.live.isPaused }
        // off, it stays off
        await a.toggleLive()
        await a.readUnit()
        #expect(!a.live.isOn && a.live.problem == nil)
        await a.toggleLive()
        try await wait("on again") { a.live.isInStep }
        // a preset from a file stays, until the unit's is picked
        let (k, i) = knob(a)
        a.open(file: try file(of: a, in: folder))
        #expect(a.live.isApart && e.preset.name == "From a file")
        a.open(row: 2)
        try await wait("the unit's") { a.live.isInStep && e.preset.name == "Preset 2" && a.openRow == 2 }
        #expect(!u.requests.contains(where: writes.contains))
        e.set(.number(0.25), of: k, at: delay)
        try await wait("the knob") { value(u, i) == 0.25 }
        await a.unit.stop()
        #expect(!a.live.isOn && u.closed && u.problems == [])
    }
    private func file(of a: AppController, in folder: URL) throws -> URL {
        var p = Preset(firmware: .amps)
        p.name = "From a file"
        try p.place(.init(a.editor.lib.models.first { $0.group == .eq && $0.hasMono }!), at: place(0, 0), a.editor.lib)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "p.json")
        try p.fileData().write(to: url)
        return url
    }

    @Test func copiesFromSlotToSlot() async throws {
        let (a, u, folder) = try await start(isLive: true), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        try await wait("live") { a.live.isInStep }
        let first = u.presets[0]!.blob, other = u.presets[2]!.blob, kept = { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0 }
        var asked: [String] = [], says = false
        a.confirmReplacing = { t, _, _ in asked.append(t); return says }
        #expect(!a.canPaste)
        a.copy(row: 5)                                          // an empty slot
        #expect(a.copied == nil)
        a.copy(row: 0)
        #expect(a.canPaste)
        // to an empty slot: nothing to ask, and what plays goes on
        await a.paste(row: 5)
        #expect(u.presets[5]?.blob == first && u.presets[5]?.name == "Preset 0" && a.unit.presets[5].bytes == first && asked == [] && kept() == 0)
        try await wait("live again") { a.live.isInStep }
        #expect(u.loaded == 2 && e.preset.name == "Preset 2" && !u.requests.contains(20))
        // over the one that plays, only after a yes
        await a.paste(row: 2)
        #expect(asked == ["Replace “Preset 2” in 1C with “Preset 0”?"] && u.presets[2]!.blob == other)
        says = true
        e.toggle(delay)
        await a.paste(row: 2)
        #expect(u.presets[2]!.blob == first && kept() == 1)
        try await wait("the new one") { a.live.isInStep && e.preset.name == "Preset 0" && a.live.slot == 2 && a.openRow == 2 && !e.hasChanges }
        // what the slot holds changed behind the app's back
        a.copy(row: 0)
        u.presets[5]!.blob = other
        await a.paste(row: 5)
        #expect(u.presets[5]!.blob == other && u.presets[0]!.blob == first)
        await a.live.stop()
        #expect(u.problems == [])
    }

    /// A preset dragged onto another in the list.
    @Test func swapsAndMovesPresets() async throws {
        let (a, u, folder) = try await start(isLive: true), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        try await wait("live") { a.live.isInStep }
        let first = u.presets[0]!.blob, playing = u.presets[2]!.blob, kept = { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0 }
        func sound() throws -> MPValue? { try PresetBlob(u.playingBytes).body()[0] }
        let heard = try sound()
        var asked: [String] = [], says = false
        a.confirmReplacing = { t, _, _ in asked.append(t); return says }
        #expect(DraggedPreset(DraggedPreset(row: 5).text)?.row == 5 && DraggedPreset("hx-place:0:5") == nil && Dragged(DraggedPreset(row: 1).text) == nil)
        #expect(!a.canMove(row: 5, to: 0) && !a.canMove(row: 2, to: 2) && a.canMove(row: 2, to: 5))
        await a.exchange(0, 2)
        #expect(asked == ["Swap “Preset 0” and “Preset 2”?"] && u.presets[0]!.blob == first && u.presets[2]!.blob == playing && kept() == 0)
        // what plays goes on, from its new slot
        says = true
        await a.exchange(0, 2)
        #expect(u.presets[0]!.blob == playing && u.presets[2]!.blob == first && u.presets[0]!.name == "Preset 2" && u.presets[2]!.name == "Preset 0" && kept() == 2)
        #expect(u.loaded == 0 && a.unit.loaded == 0 && a.unit.presets[0].bytes == playing && a.unit.presets[2].entry.name == "Preset 0")
        try await wait("there") { a.live.isInStep && a.live.slot == 0 && a.openRow == 0 && e.preset.name == "Preset 2" }
        #expect(try sound() == heard && !e.hasChanges)
        // to an empty slot, one that isn't playing
        await a.exchange(2, 5)
        #expect(asked.last == "Move “Preset 0” from 1C to 2B?" && u.presets[5]!.blob == first && a.unit.presets[2].isBlank && a.unit.presets[5].entry.name == "Preset 0")
        try await wait("live again") { a.live.isInStep }
        #expect(u.loaded == 0)
        // one of them changed behind the app's back: neither is touched
        u.presets[5]!.blob = playing
        await a.exchange(0, 5)
        #expect(u.presets[0]!.blob == playing && u.presets[5]!.blob == playing && e.message?.text.contains("2B") == true)
        // what isn't saved is asked about first
        try await wait("live once more") { a.live.isInStep }
        e.toggle(delay)
        a.confirm = { _ in .stay }
        let questions = asked.count
        a.move(row: 0, to: 2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(asked.count == questions && u.presets[0]!.blob == playing && e.hasChanges)
        await a.live.stop()
        #expect(u.problems == [])
    }

    @Test func clearsASlot() async throws {
        let (a, u, folder) = try await start(isLive: true), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        try await wait("live") { a.live.isInStep }
        let first = u.presets[0]!.blob, playing = u.presets[2]!.blob, sound = u.playingBytes
        func copies() throws -> [[UInt8]] { try ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).flatMap { try Backup.open(Data(contentsOf: $0)).presets.compactMap(\.bytes) } }
        var asked: [String] = [], says = false
        a.confirmReplacing = { t, _, _ in asked.append(t); return says }
        // nothing to clear in an empty one, and a no changes nothing
        await a.clear(row: 5); await a.clear(row: 0)
        #expect(asked == ["Clear “Preset 0” from 1A?"] && u.presets[0]!.blob == first && u.presets[5] == nil)
        says = true
        await a.clear(row: 0)
        #expect(e.message?.text == "Cleared 1A.")
        #expect(u.presets[0]!.name == "New Preset" && a.unit.presets[0].isBlank && !a.unit.presets[2].isBlank)
        #expect(try PresetBlob(u.presets[0]!.blob).holdsBlocks == false && copies() == [first])
        try await wait("live again") { a.live.isInStep }
        #expect(u.loaded == 2 && u.playingBytes == sound && !u.requests.contains(20))
        // once clear, it's as good as empty: suggested, and pasted over with nothing to ask
        a.copy(row: 2)
        await a.paste(row: 0)
        #expect(asked.count == 2 && u.presets[0]!.blob == playing)
        // the one that plays: the unit and the editor go to the empty one
        try await wait("live once more") { a.live.isInStep }
        await a.clear(row: 2)
        try await wait("the empty one") { a.live.isInStep && e.preset.blocks.isEmpty && a.openRow == 2 && !e.hasChanges }
        #expect(try PresetBlob(u.playingBytes).holdsBlocks == false && u.loaded == 2 && a.suggestedSlot == 2)
        await a.live.stop()
        #expect(u.problems == [])
    }

    @Test func startsAPresetInAnEmptySlot() async throws {
        let (a, u, folder) = try await start(isLive: true), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        a.confirmReplacing = { t, _, _ in Issue.record("asked: \(t)"); return false }
        try await wait("live") { a.live.isInStep }
        let before = u.presets.mapValues(\.blob)
        // a slot in use isn't touched, and what isn't saved isn't lost without a yes
        a.newPreset(in: 0)
        e.toggle(delay)
        a.confirm = { _ in .stay }
        a.newPreset(in: 5)
        try await Task.sleep(for: .milliseconds(300))
        #expect(u.presets.mapValues(\.blob) == before && e.hasChanges)
        a.confirm = { _ in .discard }
        a.newPreset(in: 5)
        try await wait("the new one") { a.live.isInStep && a.live.slot == 5 && a.openRow == 5 && e.preset.blocks.isEmpty && !e.hasChanges }
        #expect(u.loaded == 5 && u.presets[5]?.name == "New Preset" && u.presets.filter { $0.key != 5 }.mapValues(\.blob) == before)
        // built, named and stored there
        e.put(e.lib.models.first { $0.group == .eq && $0.hasMono }!, at: place(0, 0))
        e.edit("") { $0.name = "Mine" }
        #expect(a.destination == .slot(5))
        #expect(await a.save())
        #expect(try u.presets[5]!.name == "Mine" && PresetBlob(u.presets[5]!.blob).holdsBlocks && !a.unit.presets[5].isBlank)
        await a.live.stop()
        // not live: it opens, and the unit goes on with what it plays
        a.staysLive = false
        a.newPreset(in: 7)
        try await wait("open") { a.openRow == 7 && !a.unit.isBusy }
        #expect(e.preset.blocks.isEmpty && u.presets[7]?.name == "New Preset" && u.loaded == 5 && u.problems == [])
    }

    @Test func saveStoresOnTheUnit() async throws {
        let (a, u, folder) = try await start(isLive: true), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        try await wait("live") { a.live.isInStep }
        let stores = { u.requests.filter { $0 == 71 }.count }
        #expect(a.destination == .slot(2) && a.saveTitle == "Save in 1C")
        #expect(await a.save() && stores() == 0)                // nothing new to store
        let (k, i) = knob(a), was = value(u, i), new = was > 0.5 ? 0.125 : 0.875
        func stored(_ s: Int) throws -> Double { try PresetBlob(u.presets[s]!.blob).body()[0]![22]![3]![20]![11]![4]![i]!.number! }
        e.set(.number(new), of: k, at: delay)
        // a copy on the Mac isn't saving it
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(a.write(folder.appending(path: "copy.json")) && e.hasChanges && a.file == nil && a.destination == .slot(2))
        try await wait("the unit has it") { value(u, i) == new }
        #expect(await a.save())
        #expect(try stored(2) == new)
        #expect(!e.hasChanges, "\(e.message?.text ?? "")")
        #expect(a.file == nil && stores() == 1, "\(stores())")
        // going to another preset saves this one first
        try await wait("live again") { a.live.isInStep }
        e.set(.number(was), of: k, at: delay)
        a.confirm = { _ in .save }
        a.open(row: 0)
        try await wait("1A") { a.live.isInStep && a.live.slot == 0 && e.preset.name == "Preset 0" }
        #expect(try stored(2) == was && !e.hasChanges)
        // what isn't the slot's asks for one; a file goes back to its file
        a.new()
        e.put(e.lib.models.first { $0.group == .eq && $0.hasMono }!, at: place(0, 0))
        #expect(a.destination == .anySlot)
        #expect(await !a.save() && a.showsSending)
        a.confirm = { _ in .discard }
        let url = try file(of: a, in: folder)
        a.open(file: url)
        #expect(a.destination == .file(url))
        await a.live.stop()
        #expect(u.problems == [])
        #expect(AppController(editor: newEditor(), unit: UnitLibrary()).destination == .newFile)
    }

    /// What was in the editor before the unit came isn't lost, and doesn't go over by itself.
    @Test func keepsWhatTheEditorHad() async throws {
        let (a, u, folder) = try await start(), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        a.confirmApplying = { _ in true }
        a.open(row: 2)
        let (_, i) = knob(a), was = value(u, i)
        a.open(file: try file(of: a, in: folder))
        let mine = e.preset
        #expect(!e.hasChanges)
        a.staysLive = true
        await a.readUnit()
        try await wait("apart") { a.live.state == .on && a.live.isApart }
        // nor after a pause, or a change on the unit
        try await a.unit.readLevels()
        u.change([0, 22, 3, 20, 10], to: .bool(false))
        try await Task.sleep(for: .milliseconds(2500))
        #expect(a.live.isApart && e.preset == mine && value(u, i) == was && !u.requests.contains(where: writes.contains))
        await a.apply()
        try await wait("applied") { a.live.isInStep }
        #expect(e.preset.blocks == mine.blocks && !e.hasChanges && a.openRow == 2)
        await a.live.stop()
        #expect(u.problems == [])
    }

    /// Every edit made while the unit answers for the first time is kept too.
    @Test func keepsWhatChangesMeanwhile() async throws {
        let (a, u, _) = try await start(), e = a.editor
        a.staysLive = true
        await a.readUnit()
        #expect(a.live.state == .starting)
        e.put(e.lib.models.first { $0.group == .reverb && $0.hasMono }!, at: place(0, 4))
        try await wait("apart") { a.live.isApart }
        #expect(e.preset.blocks.count == 1 && e.hasChanges && !u.requests.contains(where: writes.contains))
        await a.live.stop()
    }

    @Test func aPresetForAnotherFirmwareStaysApart() async throws {
        let (a, u, _) = try await start(isLive: true), e = a.editor
        try await wait("live") { a.live.isInStep }
        e.firmware = .stock
        let (k, _) = knob(a)
        e.set(.number(0.375), of: k, at: delay)
        #expect(a.live.isApart && a.firmwareProblem != nil)
        a.confirmApplying = { _ in Issue.record("asked about a preset that can't go"); return true }
        await a.apply()
        #expect(!u.requests.contains(where: writes.contains))
        a.live.readAgain()
        try await wait("the unit's") { a.live.isInStep && e.firmware == .amps }
        await a.live.stop()
    }

    /// HX Edit lets path A and path B have a block at the same place.
    @Test func showsWhatHasToMove() async throws {
        let (a, u, folder) = try await start(isLive: true), e = a.editor
        defer { try? FileManager.default.removeItem(at: folder) }
        a.confirmApplying = { _ in true }
        try await wait("live") { a.live.isInStep }
        var p = Preset(firmware: .amps)
        for (path, g) in [(0, ModelGroup.delay), (1, .eq)] { p[place(path, 2)] = .init(e.lib.models.first { $0.group == g && $0.hasMono }!) }
        p.split = 1; p.merge = 10
        let both = try p.build(on: PresetBlob(syntheticBase()), e.lib).bytes
        func goes(to slot: Int) { u.loaded = slot; u.playing = nil; u.announce(4, .dict([107: .int(0), 108: .int(slot)])) }
        u.presets[0]!.blob = both
        await a.readUnit()
        try await wait("live again") { a.live.isInStep }
        goes(to: 0)
        try await wait("shown") { a.live.isRearranged && a.live.slot == 0 }
        #expect(a.live.isOn && a.live.isApart && e.preset.blocks.count == 2 && a.openRow == 0)
        // on to the next one, and back
        goes(to: 2)
        try await wait("followed") { a.live.isInStep && e.preset.name == "Preset 2" && !a.live.isRearranged }
        goes(to: 0)
        try await wait("shown again") { a.live.isRearranged }
        #expect(!u.requests.contains(where: writes.contains))
        e.toggle(e.selectedPlace!)
        try await wait("as it's shown") { a.live.isInStep && !a.live.isRearranged && u.requests.contains(21) }
        try await Task.sleep(for: .milliseconds(2500))
        #expect(a.live.isInStep && e.hasChanges && u.presets[0]!.blob == both && e.preset.blocks.count == 2)
        await a.save()
        #expect(!e.hasChanges && u.presets[0]!.blob != both && !u.requests.contains(8))
        await a.live.stop()
        #expect(u.problems == [])
    }

    @Test func problemsAreTold() async throws {
        let (a, u, _) = try await live(), e = a.editor
        u.refusesChanges = true
        e.toggle(delay)
        try await wait("refused") { a.live.problem != nil }
        #expect(a.live.isOn)
        // nor a whole preset: what's here stays
        e.put(e.lib.models.first { $0.group == .reverb && $0.hasMono }!, at: place(0, 4))
        try await wait("refused too") { a.live.waiting != nil }
        try await Task.sleep(for: .seconds(2))
        #expect(e.preset.blocks.count == 2 && a.live.waiting != nil && !a.live.isApart)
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

    private struct Parameter0: View {
        let editor: Editor, knob: Knob
        var body: some View {
            ParameterView(knob: knob, value: editor.preset[place(0, 0)]!.value(knob), stereo: false, color: .red, set: { editor.set($0, of: knob, at: place(0, 0)) })
        }
    }
    @Test func typingAValue() async throws {
        let e = newEditor(), m = e.lib.models.first { $0.group == .distortion && $0.hasMono }!
        let k = m.knobs.first { $0.kind == .decimal && $0.displayType == "knob" && $0.min == .number(0) && $0.max == .number(1) }!
        e.put(m, at: place(0, 0))
        e.set(.number(0.123), of: k, at: place(0, 0))
        func value() -> Double { e.preset[place(0, 0)]!.value(k).double }
        let w = try await show(Parameter0(editor: e, knob: k), 120, 120)
        defer { w.close() }
        var typing: NSTextView? { w.firstResponder as? NSTextView }
        func click(_ y: CGFloat) async throws {
            // through the app, as its own events come
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.sendEvent(NSEvent.mouseEvent(with: t, location: .init(x: 60, y: 120 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        func start() async throws -> NSTextView {
            try await click(102)
            for _ in 0..<100 where typing == nil { try await Task.sleep(for: .milliseconds(20)) }
            return typing!
        }
        func ended() async throws {
            for _ in 0..<100 where typing != nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(typing == nil)
        }
        func put(_ s: String, _ t: NSTextView) { t.insertText(s, replacementRange: t.selectedRange()) }

        // left as it was, it keeps the decimals that don't show
        var t = try await start()
        #expect(t.string == "1.2" && t.selectedRange() == NSRange(location: 0, length: 3))
        if let folder = ProcessInfo.processInfo.environment["HX_PICTURES"], let p = picture(of: w) {
            try NSBitmapImageRep(cgImage: p).representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: "typing.png"))
        }
        t.doCommand(by: #selector(NSResponder.insertNewline))
        try await ended()
        #expect(value() == 0.123)

        t = try await start(); put("7,5", t); t.doCommand(by: #selector(NSResponder.insertNewline))
        try await ended()
        #expect(value() == 0.75 && e.undoManager!.undoActionName == "Change \(k.name)")
        t = try await start(); put("2", t); t.doCommand(by: #selector(NSResponder.cancelOperation))
        try await ended()
        #expect(value() == 0.75)
        t = try await start(); put("loud", t); t.doCommand(by: #selector(NSResponder.insertNewline))
        try await ended()
        #expect(value() == 0.75)
        // elsewhere: the knob's name, which takes no focus
        t = try await start(); put("3", t); try await click(12)
        try await ended()
        #expect(abs(value() - 0.3) < 1e-9)

        // a command, as Save: kept before the command runs
        final class Target: NSObject { var run: () -> Void = {}; @objc func go() { run() } }
        let target = Target(), menu = NSMenu(), save = NSMenuItem(title: "Save", action: #selector(Target.go), keyEquivalent: "s")
        var saved = 0.0
        target.run = { saved = value() }
        save.target = target; menu.addItem(save)
        t = try await start(); put("4", t)
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                   characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)!
        #expect(menu.performKeyEquivalent(with: key) && abs(saved - 0.4) < 1e-9)
        try await ended()

        // turned meanwhile from elsewhere
        t = try await start(); put("9", t); e.set(.number(0.6), of: k, at: place(0, 0))
        try await ended()
        #expect(value() == 0.6)

        // a digit on the knob itself, which has the focus once clicked
        try await click(50)
        for c in ["8", "."] {
            w.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                         characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: c == "8" ? 28 : 47)!)
            for _ in 0..<100 where typing == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        t = typing!
        #expect(t.string == "8." && value() == 0.6)
        put("5", t); t.doCommand(by: #selector(NSResponder.insertNewline))
        try await ended()
        #expect(abs(value() - 0.85) < 1e-9)
    }

    /// Anywhere in a switch's part of the unit's picture, with the rings lit, which are drawn over all of it.
    @Test func pickingAFootswitch() async throws {
        let e = newEditor(), a = AppController(editor: e, unit: UnitLibrary()), size = UnitPicture.size, blank = NSImage(size: .init(width: 760, height: 514))
        for (i, g) in [ModelGroup.delay, .reverb, .modulation, .eq, .distortion, .filter].enumerated() {
            e.put(e.lib.models.first { $0.group == g && $0.hasMono }!, at: place(0, i))
            e.edit("") { $0[place(0, i)]!.footswitch = i + 1 }
        }
        let w = try await show(UnitPicture(photo: blank, rings: blank).environment(e).environment(a), size.width, size.height)
        defer { w.close() }
        for (dx, dy) in [(0.5, 0.5), (0.03, 0.04), (0.97, 0.04), (0.03, 0.96), (0.97, 0.96), (0.5, 0.2), (0.5, 0.6)] {
            for f in [2, 1, 3, 6, 4, 5] {
                let r = UnitPicture.area(f), x = r.minX + r.width * dx, y = r.minY + r.height * dy
                try await mouse(w, .leftMouseDown, x, y); try await mouse(w, .leftMouseUp, x, y)
                #expect(a.footswitch == f, "\(dx), \(dy)")
            }
        }
    }

    @Test func theColoursShowInTheirMenu() async throws {
        let e = newEditor(), a = AppController(editor: e, unit: UnitLibrary())
        e.put(e.lib.models.first { $0.group == .delay && $0.hasMono }!, at: place(0, 0))
        e.edit("") { $0[place(0, 0)]!.footswitch = 1 }
        let w = try await show(ColourMenu(footswitch: 1).environment(e).environment(a), 240, 60)
        defer { w.close() }
        // it's filled as it opens, and closed at once
        final class Opened: @unchecked Sendable { var items: [NSMenuItem] = [] }
        let opened = Opened(), o = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            guard let m = n.object as? NSMenu else { return }
            opened.items = m.items
            m.cancelTrackingWithoutAnimation()
        }
        defer { NotificationCenter.default.removeObserver(o) }
        try await mouse(w, .leftMouseDown, 150, 30); try await mouse(w, .leftMouseUp, 150, 30)
        for _ in 0..<50 where opened.items.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let items = opened.items
        #expect(items.map(\.title) == SwitchLook.colours && items.allSatisfy { $0.image != nil && $0.image?.isTemplate == false })
        if let folder = ProcessInfo.processInfo.environment["HX_PICTURES"] {
            let v = NSImage(size: .init(width: 640, height: 60), flipped: false) { r in
                for (i, half) in [NSColor.white, NSColor(white: 0.17, alpha: 1)].enumerated() {
                    half.setFill(); NSRect(x: 0, y: 30 * i, width: 640, height: 30).fill()
                    for (k, m) in items.enumerated() { m.image?.draw(in: .init(x: 10 + 52 * k, y: 5 + 30 * i, width: 20, height: 20)) }
                }
                return true
            }
            try NSBitmapImageRep(data: v.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: "colours.png"))
        }
    }

    /// A block's footswitch menu says what is on each one, and picks one.
    @Test func takenSwitchesShowInTheMenu() async throws {
        let e = newEditor(), a = AppController(editor: e, unit: UnitLibrary())
        func some(_ g: ModelGroup) -> EffectModel { e.lib.models.first { $0.group == g && $0.hasMono }! }
        let (delay, amp, reverb) = (some(.delay), some(.amp), some(.reverb)), mix = delay.knobs.first { $0.id == "Mix" }!
        for (i, m) in [delay, amp, reverb].enumerated() { e.put(m, at: place(0, i)) }
        e.edit("") {
            $0.setPedal(.exp1, at: place(0, 0))
            $0[place(0, 0)]!.footswitch = 1; $0[place(0, 1)]!.footswitch = 2; $0[place(0, 2)]!.footswitch = 2
            $0.setSwitch(2, of: mix, at: place(0, 0), e.lib)
            $0.switches[1].label = "Solo"
            try $0.setCommand(CommandKind[1], on: 8)
        }
        func title(_ f: Int, _ slot: Int, _ knob: String? = nil) -> String { e.title(ofSwitch: f, for: SwitchUse(place: place(0, slot), knob: knob)) }
        #expect(title(1, 0) == "FS1" && title(1, 1) == "FS1 – \(delay.name)" && title(1, 0, "Mix") == "FS1 – \(delay.name)")
        #expect(title(2, 0, "Mix") == "FS2 “Solo” – \(amp.name), \(reverb.name)" && title(2, 2) == "FS2 “Solo” – \(delay.name) Mix, \(amp.name)")
        #expect(title(2, 5) == "FS2 “Solo” – \(delay.name) Mix, \(amp.name) + 1 more" && title(3, 0) == "FS3 – MIDI CC" && title(4, 0) == "FS4 – Empty")

        e.selection = .place(place(0, 0))
        let titles = (1...6).map { title($0, 0) }
        let w = try await show(SelectionEditor().environment(e).environment(a).environment(a.unit), 760, 420)
        defer { w.close() }
        final class Opened: @unchecked Sendable { var titles: [String] = [] }
        let opened = Opened(), o = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            guard let m = n.object as? NSMenu else { return }
            opened.titles = m.items.map(\.title)
            m.cancelTrackingWithoutAnimation()
            if let i = m.items.firstIndex(where: { $0.title == "FS4 – Empty" }) { m.performActionForItem(at: i) }
        }
        defer { NotificationCenter.default.removeObserver(o) }
        if let folder = ProcessInfo.processInfo.environment["HX_PICTURES"], let p = picture(of: w) {
            try NSBitmapImageRep(cgImage: p).representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: "block.png"))
        }
        try await mouse(w, .leftMouseDown, 120, 81); try await mouse(w, .leftMouseUp, 120, 81)
        for _ in 0..<50 where e.preset[place(0, 0)]!.footswitch != 4 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(opened.titles.filter { !$0.isEmpty } == ["None"] + titles)
        #expect(e.preset[place(0, 0)]!.footswitch == 4)
        if let folder = ProcessInfo.processInfo.environment["HX_PICTURES"] {
            let before = Set(NSApp.windows.map(\.windowNumber))
            try await mouse(w, .leftMouseDown, 565, 220); try await mouse(w, .leftMouseUp, 565, 220)
            try await Task.sleep(for: .seconds(1))
            for o in NSApp.windows where !before.contains(o.windowNumber) && o.isVisible {
                if let p = picture(of: o) { try NSBitmapImageRep(cgImage: p).representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: "moved by.png")) }
                o.close()
            }
        }
    }

    @Test func pickingAPlace() async throws {
        let e = newEditor(), w = try await show(ChainView().environment(e).environment(AppController(editor: e, unit: UnitLibrary())), 880, 244)
        defer { w.close() }
        for p in [place(0, 3), place(1, 3), place(1, 0), place(0, 8)] {
            let x = 80 * (CGFloat(p.slot) + 1.5), y = ChainView.rowY[p.path]
            try await mouse(w, .leftMouseDown, x, y); try await mouse(w, .leftMouseUp, x, y)
            #expect(e.selection == .place(p))
        }
        for (x, s) in [(40, Editor.Selection.input), (840, .output)] {
            try await mouse(w, .leftMouseDown, CGFloat(x), 62); try await mouse(w, .leftMouseUp, CGFloat(x), 62)
            try await Task.sleep(for: .milliseconds(50))
            #expect(e.selection == s)
        }
    }

    /// The button under a block, on either path: what is selected stays.
    @Test func turningABlockOffInTheChain() async throws {
        let e = newEditor(), w = try await show(ChainView().environment(e).environment(AppController(editor: e, unit: UnitLibrary())), 880, 244)
        defer { w.close() }
        let blocks = [place(0, 1), place(0, 2), place(1, 4)]
        for (g, p) in zip([ModelGroup.distortion, .delay, .reverb], blocks) { e.put(e.lib.models.first { $0.group == g && $0.hasMono }!, at: p) }
        e.selection = .place(blocks[0])
        try await Task.sleep(for: .milliseconds(300))
        func isOn(_ p: Preset.Place) -> Bool { e.preset[p]!.states[0] }
        func click(_ p: Preset.Place, _ dx: CGFloat, _ dy: CGFloat, clicks: Int = 1) async throws {
            let x = 80 * (CGFloat(p.slot) + 1.5) + dx, y = ChainView.rowY[p.path] + dy
            for n in 1...clicks { try await mouse(w, .leftMouseDown, x, y, clicks: n); try await mouse(w, .leftMouseUp, x, y, clicks: n) }
            try await Task.sleep(for: .milliseconds(50))
        }
        for p in blocks {
            for dx in [0, -22, 22] as [CGFloat] {
                let was = isOn(p)
                try await click(p, dx, 62)
                #expect(isOn(p) != was && e.selection == .place(blocks[0]), "\(p) \(dx)")
            }
            let was = isOn(p)
            try await click(p, 0, 62, clicks: 2)                // twice, quickly: off and on
            #expect(isOn(p) == was && e.selection == .place(blocks[0]))
        }
        #expect(e.undoManager!.undoActionName.hasPrefix("Turn O"))
        // the block itself still only selects
        let was = isOn(blocks[1])
        try await click(blocks[1], 0, 0)
        for _ in 0..<50 where e.selection != .place(blocks[1]) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.selection == .place(blocks[1]) && isOn(blocks[1]) == was)
    }

    /// From what the list puts on the pasteboard for one row to the question about the other.
    @Test func droppingAPresetOnAnother() async throws {
        let (a, u, folder) = try await HXBuilderTests.start()
        defer { try? FileManager.default.removeItem(at: folder) }
        a.staysLive = false
        await a.readUnit()
        let w = try await show(PresetSidebar().environment(a).environment(a.editor).environment(a.unit), 240, 600)
        defer { w.close() }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let list = try #require(all(w.contentView!).compactMap { $0 as? NSOutlineView }.first)
        func dragged(_ row: Int) -> (any NSPasteboardWriting)? { list.dataSource?.outlineView?(list, pasteboardWriterForItem: list.item(atRow: row + 1) as Any) }
        #expect(dragged(1) == nil)                              // an empty slot stays
        var asked: [String] = []
        a.confirmReplacing = { t, _, _ in asked.append(t); return false }
        let board = NSPasteboard(name: .init("hx-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        #expect(try board.writeObjects([#require(dragged(0))]))
        // the rows' places to drop on leave no gap between them
        let targets = all(list).filter { !($0 is NSOutlineView) && !$0.registeredDraggedTypes.isEmpty }.map { ($0, $0.convert($0.bounds, to: list)) }.sorted { $0.1.minY < $1.1.minY }
        #expect(targets.count > 10 && zip(targets, targets.dropFirst()).allSatisfy { $1.1.minY - $0.1.maxY < 1 }, "\(targets.prefix(3).map(\.1))")
        let (target, at) = try #require(targets.first { $0.1.contains(.init(x: 120, y: list.rect(ofRow: 3).midY)) })
        let drag = Drag(board, list.convert(.init(x: at.midX, y: at.midY), to: nil), w)
        #expect(target.draggingEntered(drag) != [])
        #expect(target.prepareForDragOperation(drag) && target.performDragOperation(drag))
        for _ in 0..<200 where asked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(asked == ["Swap “Preset 0” and “Preset 2”?"] && u.problems == [])
        await a.unit.stop()
    }
    @MainActor private final class Drag: NSObject, @MainActor NSDraggingInfo {
        let draggingPasteboard: NSPasteboard, draggingLocation: NSPoint, draggingDestinationWindow: NSWindow?
        init(_ b: NSPasteboard, _ at: NSPoint, _ w: NSWindow) { draggingPasteboard = b; draggingLocation = at; draggingDestinationWindow = w }
        let draggingSourceOperationMask: NSDragOperation = [.copy, .move, .generic], draggedImageLocation = NSPoint.zero, draggedImage: NSImage? = nil
        let draggingSource: Any? = nil, draggingSequenceNumber = 1, springLoadingHighlight = NSSpringLoadingHighlight.none
        var draggingFormation = NSDraggingFormation.default, animatesToDestination = false, numberOfValidItemsForDrop = 1
        func slideDraggedImage(to _: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options _: NSDraggingItemEnumerationOptions = [], for _: NSView?, classes _: [AnyClass], searchOptions _: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                    using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }

    /// The heart of a tone in TONE3000's list doesn't open the tone.
    @Test func clickingAHeart() async throws {
        let t = try await ToneSetUp(), l = t.tones!
        t.opens = URL(string: "data:text/html,<h1>Made up</h1>")
        t.answers["/tones/7/favorite"] = (204, "")
        let w = try await show(ToneWindow().environment(l).environment(t.app.unit), ToneWindow.size.width, ToneWindow.size.height)
        defer { w.close() }
        func eventually(_ done: () -> Bool) async throws {
            for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(done())
        }
        try await eventually { l.showsPage && !l.page.isLoading && l.tones?.count == 1 }
        try await Task.sleep(for: .milliseconds(300))           // until the list is drawn
        try await mouse(w, .leftMouseDown, 309, 89); try await mouse(w, .leftMouseUp, 309, 89)
        try await eventually { l.tones?.first?.is_favorite == false && l.marking.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(l.showsPage && l.tone == nil && !l.isProblem)
        l.leave()
    }

    /// The power sign is in the middle of its ring, also on a display that isn't Retina.
    @Test func thePowerSignIsCentered() throws {
        /// How far to the right of the middle it is drawn, in points.
        func offset(_ v: some View, _ scale: CGFloat) throws -> CGFloat {
            let r = ImageRenderer(content: v.foregroundStyle(.white))
            r.scale = scale
            let i = try #require(r.cgImage), b = NSBitmapImageRep(cgImage: i)
            var sum = 0.0, x0 = 0.0
            for y in 0..<i.height { for x in 0..<i.width { let a = b.colorAt(x: x, y: y)?.alphaComponent ?? 0; sum += a; x0 += a * (Double(x) + 0.5) } }
            return (x0 / sum - Double(i.width) / 2) / scale
        }
        for (size, line) in [(20.0, 1.5), (32, 2)] {
            for scale in [1.0, 2] { #expect(try abs(offset(PowerIcon(size: size, line: line), scale)) < 0.05, "\(size) at \(scale)") }
        }
    }

    /// The split and the merge, by their circles or their lines: a delay after path B's flanger ends up alongside it.
    @Test func draggingTheSplitAndTheMerge() async throws {
        let e = newEditor(), w = try await show(ChainView().environment(e).environment(AppController(editor: e, unit: UnitLibrary())), 880, 244)
        defer { w.close() }
        func drag(from x: Int, _ y: CGFloat, to: Int, holding: () throws -> Void = {}) async throws {
            let a = 80 * CGFloat(x), b = 80 * CGFloat(to)
            try await Task.sleep(for: .milliseconds(300))       // until what changed is drawn
            try await mouse(w, .leftMouseDown, a, y)
            for i in 1...5 { try await mouse(w, .leftMouseDragged, a + (b - a) * CGFloat(i) / 5, y) }
            try await Task.sleep(for: .milliseconds(200))
            try holding()
            try await mouse(w, .leftMouseUp, b, y)
        }
        let folder = ProcessInfo.processInfo.environment["HX_PICTURES"]
        for (g, at) in [(ModelGroup.distortion, place(0, 1)), (.modulation, place(1, 3)), (.delay, place(0, 4))] { e.put(e.lib.models.first { $0.group == g && $0.hasMono }!, at: at) }
        e.selection = .place(place(0, 1))
        #expect(e.preset.split == 4 && e.preset.merge == 5)
        try await drag(from: 5, 62, to: 6) {
            #expect(e.preset.merge == 5)                        // it goes when it's let go
            if let folder { try NSBitmapImageRep(cgImage: #require(picture(of: w))).representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: "merge moving.png")) }
        }
        #expect(e.preset.split == 4 && e.preset.merge == 6 && e.selection == .place(place(0, 1)), "\(e.selection), \(e.preset.split), \(e.preset.merge)")
        #expect(e.undoManager!.undoActionName == "Move Merge")
        try await drag(from: 6, 62, to: 5)
        #expect(e.preset.merge == 5)
        // by the line, and no further than path B's block
        try await drag(from: 4, 115, to: 2)
        #expect(e.preset.split == 2 && e.preset.merge == 5)
        try await drag(from: 2, 62, to: 8)
        #expect(e.preset.split == 4 && e.preset.merge == 5)
        try await Task.sleep(for: .milliseconds(300))
        for (x, s) in [(4, Editor.Selection.split), (5, .merge)] {
            try await mouse(w, .leftMouseDown, 80 * CGFloat(x), 62); try await mouse(w, .leftMouseUp, 80 * CGFloat(x), 62)
            try await Task.sleep(for: .milliseconds(50))
            #expect(e.selection == s, "\(e.selection), \(e.preset.split), \(e.preset.merge)")
        }
    }
}
}

/// A made-up GitHub.
@MainActor @Suite struct UpdatesTests {
    final class GitHub: @unchecked Sendable { var status = 200, body = #"{"tag_name":"v1.0.10"}"#, asked = 0, isDown = false }
    private func make(_ g: GitHub, _ d: UserDefaults, current: String? = "1.0.9") -> Updates {
        Updates(current: current, defaults: d) { r in
            g.asked += 1
            if g.isDown { throw URLError(.notConnectedToInternet) }
            #expect(r.url == Updates.latest && r.httpMethod == "GET" && r.value(forHTTPHeaderField: "Authorization") == nil)
            return (Data(g.body.utf8), HTTPURLResponse(url: r.url!, statusCode: g.status, httpVersion: nil, headerFields: nil)!)
        }
    }
    @Test func versions() {
        typealias V = Updates.Version
        #expect(V("v1.0.10")! > V("1.0.9")! && V("1.1")! > V("1.0.9")! && V("2")! > V("1.9.9")! && V("1.0")! == V("1.0.0")! && !(V("1.0.9")! < V("v1.0.9")!))
        for bad in ["", "v", "1..0", "1.0-beta", "1.0/../x", "-1", "1.2.3.4.5"] { #expect(V(bad) == nil, "\(bad)") }
        #expect(V("v1.0.10")!.page.absoluteString == "https://github.com/aenima-x/HX-EditNam/releases/tag/v1.0.10")
    }
    @Test func tellsOfANewerOne() async {
        let g = GitHub(), d = UserDefaults(suiteName: "hx-tests-\(UUID().uuidString)")!, u = make(g, d), day = Date(timeIntervalSince1970: 1e9)
        #expect(u.available == nil)
        await u.checkIfDue(now: day)
        #expect(u.available == .init("1.0.10"))
        // not again the same day, but it's still told; and not any more once it's installed
        let again = make(g, d)
        await again.checkIfDue(now: day + 3600)
        #expect(g.asked == 1 && again.available == .init("1.0.10") && make(g, d, current: "1.0.10").available == nil)
        again.dismiss()
        #expect(again.available == nil && make(g, d).available == nil)
        // a later one is told of, and the one dismissed too when the person asks
        #expect(await again.check() == .newer(.init("1.0.10")!) && again.available != nil)
        again.dismiss()
        g.body = #"{"tag_name":"v1.1.0"}"#
        await again.checkIfDue(now: day + 90_000)
        #expect(again.available == .init("1.1"))
        again.isAutomatic = false
        let asked = g.asked, off = make(g, d)
        await off.checkIfDue(now: day + 900_000)
        #expect(g.asked == asked && !off.isAutomatic)
    }
    @Test func saysNothingWhenItCant() async {
        let g = GitHub(), d = UserDefaults(suiteName: "hx-tests-\(UUID().uuidString)")!, u = make(g, d)
        g.body = #"{"tag_name":"v1.0.9"}"#
        #expect(await u.check() == .none(.init("1.0.9")!) && u.available == nil)
        for change in [{ g.isDown = true }, { g.isDown = false; g.status = 403 }, { g.status = 200; g.body = "<html>" }, { g.body = #"{"tag_name":"https://evil.example"}"# }] {
            change()
            await u.checkIfDue()
            guard case .failed = await u.check() else { Issue.record("it answered"); continue }
            #expect(u.available == nil && d.object(forKey: "updateChecked") == nil)
        }
        #expect(make(g, d, current: nil).available == nil)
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
        a.staysLive = false
        await a.unit.read()
        try #require(a.unit.source == .unit && a.unit.state == .idle)
        let before = a.unit.presets, playing = a.unit.loaded
        try #require(before[slot].bytes == nil, "\(name) isn't empty")
        a.unitRuns(.amps)                                       // what the unit these are for runs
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

/// A preset that puts the footswitches to work, stored on a made-up unit, or a real one with HX_SWITCH_SLOT=32C: a slot that
/// is empty or holds a test preset. It isn't loaded. The colours are ones seen in a unit's presets.
@MainActor @Suite struct SwitchTrial {
    private static let name = "FS TEST"
    private func trial(_ a: AppController, _ slot: Int) async throws {
        try #require(a.unit.source == .unit && a.unit.state == .idle)
        let before = a.unit.presets, playing = a.unit.loaded, e = a.editor
        try #require(before[slot].bytes == nil || ["MAC APP TEST", Self.name].contains(before[slot].entry.name), "\(PresetEntry.slot(slot)) holds \(before[slot].entry.name)")
        try #require(playing != slot, "the unit is playing it")
        func model(_ g: ModelGroup, _ knob: String) -> EffectModel { e.lib.models.first { m in m.group == g && m.hasMono && !m.legacy && m.addedBy == nil && m.knobs.contains { $0.id == knob && $0.kind == .decimal } }! }
        let drive = e.lib.models.first { $0.line6Name == "Scream 808" }!, delay = model(.delay, "Mix"), reverb = model(.reverb, "Mix")
        func knob(_ m: EffectModel, _ id: String) -> Knob { m.knobs.first { $0.id == id }! }
        e.new()
        e.put(drive, at: place(0, 1)); e.put(delay, at: place(0, 4)); e.put(reverb, at: place(0, 6))
        var p = e.preset
        p.name = Self.name
        func move(_ f: Int, _ m: EffectModel, _ id: String, _ at: Preset.Place, _ off: Double, _ on: Double) {
            p.setSwitch(f, of: knob(m, id), at: at, e.lib)
            p.setSwitchValue(.number(off), pressed: false, of: knob(m, id), at: at)
            p.setSwitchValue(.number(on), pressed: true, of: knob(m, id), at: at)
        }
        p[place(0, 1)]!.footswitch = 1; p[place(0, 4)]!.footswitch = 3; p[place(0, 6)]!.footswitch = 4
        move(2, delay, "Mix", place(0, 4), 0.125, 0.625)
        move(4, drive, "Gain", place(0, 1), 0.25, 0.75)
        move(5, reverb, "Mix", place(0, 6), 0.125, 0.75)
        p.switches[0] = SwitchLook(label: "Red Drive", colour: 2)
        p.switches[1] = SwitchLook(label: "Green Mix", colour: 6)
        p.switches[2] = SwitchLook(label: "Blue Hold", colour: 8, momentary: true)
        p.switches[4] = SwitchLook(label: "Violet Verb", colour: 9)
        e.edit("") { [p] in $0 = p }
        try #require(e.preset.problems(e.lib).isEmpty)
        let sending = e.preset
        try await a.send(to: slot, loads: false)
        await a.unit.read()
        try #require(a.unit.state == .idle)
        let after = a.unit.presets
        for (x, y) in zip(before, after) where x.id != slot { #expect(x == y, "\(x.entry.slot) changed") }
        #expect(after[slot].entry.name == Self.name && a.unit.loaded == playing)
        var back = try Preset.read(PresetBlob(after[slot].bytes!), name: Self.name, e.lib).preset
        back.base = sending.base; back.unitSlot = sending.unitSlot
        for p in back.places { for (k, v) in back[p]?.values ?? [:] { if let s = sending[p]?.values[k], Float(s.double) == Float(v.double) { back[p]!.values[k] = s } } }   // the unit keeps 32 bits
        #expect(back == sending)
        print("switches: \(PresetEntry.slot(slot)) had \(before[slot].bytes == nil ? "nothing" : before[slot].entry.name), holds \(Self.name): \(sending.blocks.map { e.lib[$0.model]!.name }); the other \(after.count - 1) as before; playing \(playing.map(PresetEntry.slot) ?? "?")")
    }

    @Test func onAMadeUpUnit() async throws {
        let (a, u, folder) = try await start()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await trial(a, 126)
        #expect(u.problems == [])
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HX_SWITCH_SLOT"] != nil)) func onARealUnit() async throws {
        let name = ProcessInfo.processInfo.environment["HX_SWITCH_SLOT"]!, slot = try #require((0..<128).first { PresetEntry.slot($0) == name })
        // what was there goes where the app keeps it
        let kept = URL.applicationSupportDirectory.appending(path: "HX Preset Builder/Replaced Presets")
        let a = AppController(editor: newEditor(), unit: UnitLibrary(), replacedFolder: kept)
        a.staysLive = false
        await a.unit.read()
        a.unitRuns(.amps)                                       // what the unit this is for runs
        try await trial(a, slot)
    }
}

/// Edits a preset live on a real unit: HX_LIVE_SLOT=32C. It loads the slot, makes every kind of change to what plays, and goes back
/// to the preset the unit was on. Nothing is stored: at the end all the slots have to hold what they did.
@MainActor @Suite struct LiveOnRealUnit {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HX_LIVE_SLOT"] != nil)) func editsOne() async throws {
        func wait(_ what: String, until done: () -> Bool) async throws {
            let start = ContinuousClock.now
            while !done(), .now - start < .seconds(12) { try await Task.sleep(for: .milliseconds(20)) }
            try #require(done(), "\(what)")
            print("live: \(what), \((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds])))")
        }
        let name = ProcessInfo.processInfo.environment["HX_LIVE_SLOT"]!, slot = try #require((0..<128).first { PresetEntry.slot($0) == name })
        let a = AppController(editor: newEditor(), unit: UnitLibrary(), replacedFolder: nil), e = a.editor
        a.staysLive = false
        await a.unit.read()
        try #require(a.unit.source == .unit && a.unit.state == .idle)
        let before = a.unit.presets, home = try #require(a.unit.loaded)
        try #require(home != slot)
        a.unitRuns(.amps)                                       // what the unit these are for runs
        a.confirmApplying = { _ in Issue.record("asked to apply"); return false }

        await a.toggleLive()
        try await wait("opened \(PresetEntry.slot(home))") { a.live.isInStep }
        guard !e.hasChanges else { await a.live.stop(); Issue.record("what the unit plays has changes that aren't stored"); return }
        var failure: Error?
        do {
            a.open(row: slot)
            try await wait("the unit went to \(name)") { a.live.isInStep && a.live.slot == slot }
            let original = e.preset, lib = e.lib
            /// What the unit has differently would take the place of what's here once it's read.
            func step(_ what: String, _ change: () -> Void) async throws {
                change()
                let mine = e.preset, start = ContinuousClock.now
                await a.live.finish()
                let took = ContinuousClock.now - start
                try await Task.sleep(for: .milliseconds(2700))
                var unit = e.preset
                let d = mine.differences(from: &unit, lib)
                try #require(d.isEmpty && a.live.isInStep && a.live.problem == nil, "\(what): \(d) \(a.live.waiting ?? "") \(a.live.problem ?? "") \(e.message?.text ?? "")")
                print("live: \(what), \(took.formatted(.units(allowed: [.milliseconds])))")
            }
            let free = e.preset.places.filter { p in p.path == 0 && e.preset[p] == nil && e.preset[place(1, p.slot)] == nil }
            let at = try #require(free.first), last = try #require(free.last), delay = try #require(lib.models.first { $0.group == .delay && $0.hasMono && $0.hasStereo })
            let k = try #require(delay.knobs.first { $0.kind == .decimal && $0.max == .number(1) }), m = try #require(delay.knobs.last { $0.kind == .decimal && $0.max == .number(1) && $0.id != k.id })
            try await step("a block") { e.put(delay, at: at) }
            try await step("its knobs") { for x in 1...10 { e.set(.number(Double(x) / 20), of: k, at: at) } }
            try await step("off") { e.toggle(at) }
            try await step("on") { e.toggle(at) }
            try await step("stereo") { e.edit("") { try $0.setStereo(true, at: at, lib) } }
            try await step("on EXP 1") { e.edit("") { $0.setController(.exp1, of: k, at: at, lib) } }
            try await step("another for each snapshot") { e.edit("") { $0.setSnapshotBypass(true, at: at); $0.setController(.snapshots, of: m, at: at, lib) } }
            try await step("snapshot 2") { e.selectSnapshot(1) }
            try await step("changed there") { e.toggle(at); e.set(.number(0.25), of: m, at: at) }
            try await step("back to the first") { e.selectSnapshot(0) }
            try await step("a name for the second") { e.edit("") { $0.snapshotNames[1] = "SOLO" } }
            try await step("on path B") { e.move(at, to: place(1, at.slot)) }
            try await step("back on path A, farther") { e.move(place(1, at.slot), to: last) }
            let irs = (a.unit.irEntries ?? []).filter { !$0.md5.isEmpty }.map(\.slot)
            if let ir = lib.models.first(where: { $0.blockType == FirmwareModel.irType && $0.hasMono }), let pick = ir.knobs.first(where: \.picksIR), irs.count > 1, at != last {
                try await step("an IR") { e.put(ir, at: at); e.set(.number(Double(irs[0])), of: pick, at: at) }
                try await step("another IR") { e.set(.number(Double(irs[1])), of: pick, at: at) }
                e.remove(at)
            }
            try await step("all of it gone") { e.remove(last); e.edit("") { $0.snapshotNames = original.snapshotNames } }
            var playing = original
            let d = e.preset.differences(from: &playing, lib)
            #expect(d.isEmpty, "\(d)")
        } catch { failure = error }
        if !a.live.isOn { a.live.start(); try? await wait("opened to go back") { a.live.isInStep } }
        a.editor.markSaved()
        a.live.load(home)
        try? await wait("back on \(PresetEntry.slot(home))") { a.live.slot == home && a.live.isInStep }
        await a.live.stop()
        await a.unit.read()
        for (x, y) in zip(before, a.unit.presets) { #expect(x == y, "\(x.entry.slot) changed") }
        #expect(a.unit.presets.count == before.count && a.unit.loaded == home)
        print("live: every slot as before; playing \(a.unit.loaded.map(PresetEntry.slot) ?? "?")")
        if let failure { throw failure }
    }
}

/// Drawing the view into a bitmap leaves out lists and materials. A process may take a picture of its own windows,
/// but Swift no longer offers the call.
/// `sharp`: at the screen's own resolution, which has two pixels a point.
@MainActor func picture(of w: NSWindow, sharp: Bool = false) -> CGImage? {
    typealias Call = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    return unsafeBitCast(f, to: Call.self)(.null, 8, UInt32(w.windowNumber), sharp ? 1 | 8 : 1 | 16)?.takeRetainedValue()
}

/// Pictures of the window, which shows for a moment: HX_PICTURES=folder, with HX_BACKUP for real presets.
extension Windows { @MainActor @Suite(.serialized) struct Pictures {
    private nonisolated static let env = ProcessInfo.processInfo.environment

    @Test(.enabled(if: env["HX_PICTURES"] != nil)) func draw() async throws {
        let dir = URL(filePath: Self.env["HX_PICTURES"]!)
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)      // as the app does
        for (name, setUp) in [
            ("main", { a in if let r = a.unit.presets.first?.id { a.open(row: r) } }),
            ("merge", { a in a.open(row: 8); a.editor.selection = .merge }),
            ("update", { a in
                let d = UserDefaults(suiteName: "hx-tests-\(UUID().uuidString)")!
                d.set("1.1.0", forKey: "updateSeen")
                a.updates = Updates(current: "1.0.9", defaults: d); a.new()
            }),
            ("output", { a in a.open(row: 8); a.editor.selection = .output; a.editor.edit("") { $0.outputValues["gain"] = .number(-3.5) } }),
            ("input", { a in a.open(row: 8); a.editor.selection = .input }),
            ("icons", { a in                                    // with HX_ARTWORK, what Real Gear Pictures turns off
                a.editor.new(); a.editor.realPictures = false
                for (i, g) in [ModelGroup.distortion, .modulation, .delay, .reverb].enumerated() { a.editor.put(a.editor.lib.models.first { $0.group == g && $0.hasMono }!, at: place(0, 2 * i)) }
            }),
            ("notice", { a in a.open(row: 10); a.editor.selection = .place(place(0, 8)) }),
            ("empty", { a in a.new() }),
            ("live", { a in a.editor.put(a.editor.lib.models.first { $0.group == .amp }!, at: place(0, 5)) }),
            ("commands", { a in
                a.tab = .commands
                a.editor.edit("") { try $0.add(CommandExample.all[0]); try $0.setCommand(CommandKind[18], on: 0) }
            }),
            ("switches", { a in
                a.editor.new(); a.tab = .switches
                let e = a.editor, delay = e.lib.models.first { $0.group == .delay && $0.hasMono }!, amp = e.lib.models.first { $0.group == .amp }!
                e.put(delay, at: place(0, 3)); e.put(amp, at: place(0, 1))
                e.edit("") {
                    $0[place(0, 3)]!.footswitch = 1
                    $0.setSwitch(1, of: amp.knobs.first { $0.kind == .decimal }!, at: place(0, 1), e.lib)
                    $0.setSwitch(1, of: delay.knobs.first { $0.id == "Mix" }!, at: place(0, 3), e.lib)
                    $0.switches[0] = SwitchLook(label: "Solo", colour: 6)
                    $0[place(0, 1)]!.footswitch = 4
                }
                for (i, g) in [(5, ModelGroup.reverb), (6, .modulation), (7, .eq)] { e.put(e.lib.models.first { $0.group == g && $0.hasMono }!, at: place(0, i)) }
                e.edit("") {
                    $0[place(0, 5)]!.footswitch = 2; $0[place(0, 6)]!.footswitch = 3; $0[place(0, 7)]!.footswitch = 6
                    $0.switches[1] = SwitchLook(label: "Sixteen Letters!", colour: 9)
                    $0.switches[5] = SwitchLook(label: "No Light", colour: 11)
                }
                e.toggle(place(0, 6))
            }),
            ("favorites", { a in
                a.editor.new()
                for (i, (g, name)) in [(ModelGroup.delay, "Slapback"), (.amp, "Clean for the verse"), (.reverb, nil)].enumerated() {
                    let m = a.editor.lib.models.first { $0.group == g && $0.hasMono }!
                    a.editor.put(m, at: place(0, i))
                    try? a.favorites.add(a.editor.preset[place(0, i)]!, as: name ?? m.name, snapshot: 0, firmware: a.editor.firmware)
                }
            }),
        ] as [(String, (AppController) -> Void)] {
            var a = AppController(editor: newEditor(), unit: UnitLibrary())
            if name == "live" {
                a = try await start().0
                a.live.start()
                for _ in 0..<300 where !a.live.isInStep { try await Task.sleep(for: .milliseconds(20)) }
            }
            if name != "empty", name != "live", let b = Self.env["HX_BACKUP"] { try a.unit.open(backup: Data(contentsOf: URL(filePath: b)), name: "Backup") }
            if name == "empty" { a = AppController(editor: newEditor(), unit: UnitLibrary(unit: HXUnit(connect: { FakeUnit() }, identify: { throw USBError.otherModel("HX Stomp") }))); a.unit.look() }
            setUp(a)
            let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 1320, height: 860), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: MainView(showsFavorites: name == "favorites").environment(a).environment(a.editor).environment(a.unit))
            w.setContentSize(.init(width: 1320, height: 860))
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(2))
            let rep = NSBitmapImageRep(cgImage: try #require(picture(of: w)))
            try rep.representation(using: .png, properties: [:])!.write(to: dir.appending(path: "\(name).png"))
            if name == "live" {                                  // the list as it looks when it has the keyboard: the open preset's row is blue
                func rows(_ v: NSView) -> [NSTableRowView] { (v as? NSTableRowView).map { [$0] } ?? v.subviews.flatMap(rows) }
                for r in rows(try #require(w.contentView)) where r.isSelected { r.isEmphasized = true }
                try await Task.sleep(for: .milliseconds(500))
                try NSBitmapImageRep(cgImage: try #require(picture(of: w))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: "live, list.png"))
            }
            if name == "favorites" {
                let s = NSWindow(contentRect: .init(x: 0, y: 0, width: 290, height: 190), styleMask: [.titled], backing: .buffered, defer: false)
                s.isReleasedWhenClosed = false
                s.contentView = NSHostingView(rootView: FavoriteForm(block: a.editor.preset.blocks[0], name: "slapback").environment(a).environment(a.editor))
                s.orderFrontRegardless()
                try await Task.sleep(for: .seconds(1))
                try NSBitmapImageRep(cgImage: try #require(picture(of: s))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: "favorite.png"))
                s.close()
            }
            if name == "live" {
                await a.live.stop()
                let s = NSWindow(contentRect: .init(x: 0, y: 0, width: 400, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
                s.isReleasedWhenClosed = false
                s.contentView = NSHostingView(rootView: SettingsView().environment(a.unit))
                s.orderFrontRegardless()
                for _ in 0..<300 where a.unit.levels == nil || a.unit.isBusy { try await Task.sleep(for: .milliseconds(20)) }
                try await Task.sleep(for: .seconds(0.5))
                try NSBitmapImageRep(cgImage: try #require(picture(of: s))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: "settings.png"))
                s.close()
            }
            if name == "empty" {
                let s = NSWindow(contentRect: .init(x: 0, y: 0, width: 420, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
                s.isReleasedWhenClosed = false
                s.contentView = NSHostingView(rootView: FirmwareView().environment(a))
                s.orderFrontRegardless()
                try await Task.sleep(for: .seconds(1))
                try NSBitmapImageRep(cgImage: try #require(picture(of: s))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: "firmware.png"))
                s.close()
            }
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
                await t.tones.save(t.tones.captures![0]); await t.tones.save(t.tones.captures![1])
            }
            let w = NSWindow(contentRect: .init(x: 0, y: 0, width: ToneWindow.size.width, height: ToneWindow.size.height), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ToneWindow().environment(t.tones).environment(t.app.unit))
            w.setContentSize(ToneWindow.size)
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(1.5))
            try NSBitmapImageRep(cgImage: try #require(picture(of: w))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: signedIn ? "tones.png" : "welcome.png"))
            // its own page: a made-up one, or none
            let page = Data("<body style='background:#111;color:#eee;font:20px system-ui;padding:40px'><h1>A made-up page</h1>Tones go here.".utf8).base64EncodedString()
            t.tones.leave()
            t.opens = URL(string: signedIn ? "data:text/html;base64,\(page)" : "https://127.0.0.1:49151/")
            let browsing = Task { await t.tones.browse() }
            try await Task.sleep(for: .seconds(2))
            try NSBitmapImageRep(cgImage: try #require(picture(of: w))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: signedIn ? "tones page.png" : "tones no page.png"))
            t.tones.page.close()
            await browsing.value
            w.close()
        }
        let (a, u, folder) = try await start(), nam = try NAMCapture(file: madeUpCapture(seed: 1)).samples(matched: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        func other(_ n: UInt8) -> [UInt8] { var s = nam; s[8191] = n; return s }
        u.irs = [1: ("Fender Twin Reverb Clean - SM57 KSM137", nam), 2: ("Plexi Crunch", other(1)), 4: ("My Amp", other(2)), 5: ("G12M Greenbk 212 O Hi-Gn All+Room Mono Celestion", Array(repeating: 1, count: 8192)), 22: ("Acoustic Body", Array(repeating: 2, count: 8192)), 23: ("Out of Reach", other(3))]
        var p = Preset(firmware: .amps), b = Preset.Block(try #require(a.editor.lib.models.first { $0.name == "NAM A2 Lite" }))
        b.values["Index"] = .number(2)
        try p.place(b, at: place(0, 0), a.editor.lib)
        for i in [0, 2] { u.presets[i] = ("Uses NAM", try p.build(on: PresetBlob(syntheticBase()), a.editor.lib).bytes) }
        await a.unit.read()
        await a.irs.look()
        for kind in IRWindow.Kind.allCases {
            let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 860), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: IRWindow(kind: kind).environment(a.irs).environment(a.unit))
            w.setContentSize(.init(width: 760, height: 860))
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(1.5))
            try NSBitmapImageRep(cgImage: try #require(picture(of: w))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: "irs \(kind.rawValue).png"))
            w.close()
        }
        // the blocks that play them, with a long name
        a.open(row: 0)
        a.editor.put(try #require(a.editor.lib.models.first { $0.blockType == FirmwareModel.irType && $0.group == .ir }), at: place(0, 1))
        for (at, slot, name) in [(place(0, 0), 1, "slot nam"), (place(0, 1), 5, "slot ir")] {
            a.editor.selection = .place(at)
            let block = try #require(a.editor.preset[at]), k = try #require(a.editor.lib[block.model]?.knobs.first { $0.picksIR })
            a.editor.set(.number(Double(slot)), of: k, at: at)
            let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SelectionEditor().environment(a).environment(a.editor).environment(a.unit).frame(maxHeight: .infinity, alignment: .top))
            w.setContentSize(.init(width: 760, height: 400))
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(1.5))
            try NSBitmapImageRep(cgImage: try #require(picture(of: w))).representation(using: .png, properties: [:])!.write(to: dir.appending(path: "\(name).png"))
            w.close()
        }
    }
}}

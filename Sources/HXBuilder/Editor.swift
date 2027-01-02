import Foundation
import HXCore
import Observation

/// The preset being edited, and everything that changes it. Undo keeps the old preset: it is a plain value.
@MainActor @Observable final class Editor {
    typealias Place = Preset.Place
    enum Selection: Equatable { case place(Place), split, merge, input, output }
    /// What a file on disk or the last run left.
    struct Draft: Codable { var preset: Data, saved: Data? }

    let catalog: Catalog
    private(set) var preset: Preset { didSet { if preset != oldValue { changed() } } }
    /// Told of every change to the preset, and when another one takes its place.
    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored var replaced: () -> Void = {}
    var selection = Selection.place(Place(path: 0, slot: 0))
    /// The gear's own names, as hx-effects-nam-lite's builds show them.
    var realNames = true { didSet { defaults.set(realNames, forKey: "realNames") } }
    /// The gear's pictures, or the icon of each kind of effect.
    var realPictures = true { didSet { defaults.set(realPictures, forKey: "realPictures") } }
    /// Something to tell the person, shown for a moment.
    private(set) var message: Message?
    /// What the open preset had on the unit that the editor doesn't hold.
    private(set) var notKept: [String] = []
    private(set) var copied: Preset.Block?

    struct Message: Equatable { let id = UUID(); let text: String }

    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var libraries: [String: ModelLibrary] = [:]
    @ObservationIgnored private var beforeDrag: Preset?
    @ObservationIgnored let defaults: UserDefaults
    /// The preset as last opened or saved.
    private var saved: Preset

    init(catalog: Catalog, defaults: UserDefaults = .standard) {
        self.catalog = catalog
        self.defaults = defaults
        let p = Preset(firmware: defaults.string(forKey: "firmware").flatMap(Firmware.init) ?? .amps)
        preset = p
        saved = p
        if defaults.object(forKey: "realNames") as? Bool == false { realNames = false }
        if defaults.object(forKey: "realPictures") as? Bool == false { realPictures = false }
    }

    var lib: ModelLibrary { library(preset.firmware) }
    func library(_ fw: Firmware) -> ModelLibrary {
        let key = "\(fw.rawValue) \(realNames)"
        if let l = libraries[key] { return l }
        let l = ModelLibrary(catalog, firmware: fw, realNames: fw != .stock && realNames)
        libraries[key] = l
        return l
    }

    /// Whether anything would be lost by opening another preset. Which snapshot is shown doesn't count, nor where the
    /// expression pedals are.
    var hasChanges: Bool {
        var a = saved
        a.selectSnapshot(preset.snapshot)
        a.base = preset.base; a.unitSlot = preset.unitSlot
        a.movePedals(as: preset)
        return a != preset
    }

    /// Whether `unit`, which the unit plays, is what this preset was when it was last opened or saved.
    func cameFrom(_ unit: Preset) -> Bool {
        var a = saved, b = unit
        a.selectSnapshot(unit.snapshot)
        a.movePedals(as: unit)
        return a.differences(from: &b, lib).isEmpty
    }

    // MARK: Changing it

    func say(_ text: String) { message = Message(text: text) }
    func clearMessage(_ m: Message) { if message == m { message = nil } }

    func edit(_ name: String, _ change: (inout Preset) throws -> Void) {
        var new = preset
        do { try change(&new) } catch { return say(error.localizedDescription) }
        if let f = new.overfullSwitch, new.switchUses(f) > preset.switchUses(f) { return say("FS\(f) has \(Preset.switchLimit) things on it already, the most the unit takes.") }
        new.clearUnusedSwitches()
        guard new != preset else { return }
        let old = preset
        preset = new
        if beforeDrag == nil { registerUndo(old, name) }
    }
    /// Everything edited until `endDrag` is one step to undo.
    func beginDrag() { if beforeDrag == nil { beforeDrag = preset } }
    func endDrag(_ name: String) {
        guard let old = beforeDrag else { return }
        beforeDrag = nil
        if old != preset { registerUndo(old, name) }
    }
    private func registerUndo(_ old: Preset, _ name: String) {
        undoManager?.registerUndo(withTarget: self) { e in
            MainActor.assumeIsolated {
                e.registerUndo(e.preset, name)
                e.preset = old
            }
        }
        undoManager?.setActionName(name)
    }

    var selectedPlace: Place? { if case .place(let p) = selection { p } else { nil } }
    var selectedBlock: Preset.Block? { selectedPlace.flatMap { preset[$0] } }
    func model(at p: Place) -> EffectModel? { preset[p].flatMap { lib[$0.model] } }

    func put(_ m: EffectModel, stereo: Bool = false, at p: Place) {
        var b = Preset.Block(m, stereo: stereo)
        b.snapshotBypass = false                                // the same in every snapshot, until the person says otherwise
        edit("Add \(m.name)") { try $0.place(b, at: p, lib) }
        if preset[p]?.model == m.id { selection = .place(p) }
    }
    func move(_ from: Place, to: Place) {
        guard preset[from] != nil else { return }
        let before = preset
        edit("Move Block") { try $0.move(from, to: to) }
        if preset != before { selection = .place(to) }
    }
    func remove(_ p: Place) { edit("Remove Block") { $0.remove(at: p) } }
    func toggle(_ p: Place) { edit(preset[p]?.states[preset.snapshot] == true ? "Turn Off Block" : "Turn On Block") { $0.toggleBlock(at: p) } }
    func reset(_ p: Place) {
        guard let m = model(at: p) else { return }
        edit("Reset Block") {
            guard let old = $0[p] else { return }
            var b = Preset.Block(m, stereo: old.stereo)
            b.states = old.states; b.snapshotBypass = old.snapshotBypass
            b.footswitch = old.footswitch; b.midiCC = old.midiCC; b.pedal = old.pedal
            $0[p] = b
        }
    }
    func copy(_ p: Place) { if let b = preset[p] { copied = b } }
    /// Footswitches, MIDI CCs and pedals stay with the block they were copied from.
    func paste(at p: Place) {
        guard var b = copied else { return }
        b.footswitch = nil; b.midiCC = nil; b.pedal = nil
        edit("Paste Block") { try $0.place(b, at: p, lib) }
    }
    func set(_ v: KnobValue, of k: Knob, at p: Place) {
        var split = false
        edit("Change \(k.name)") { split = $0.turn(v, of: k, at: p, lib) }
        if split { say("\(k.name) now has its own value in each snapshot.") }
    }
    /// Not a step to undo, as it changes nothing in the preset but where it starts.
    func selectSnapshot(_ k: Int) { preset.selectSnapshot(k) }

    /// The build the unit runs, which the unit can't tell.
    var firmware: Firmware {
        get { preset.firmware }
        set {
            guard newValue != preset.firmware else { return }
            defaults.set(newValue.rawValue, forKey: "firmware")
            let clean = !hasChanges
            var lost = 0
            edit("Change Firmware") { lost = $0.adapt(to: library(newValue)) }
            if lost > 0 { say("\(lost) block\(lost == 1 ? "" : "s") the \(newValue.label) doesn't have \(lost == 1 ? "was" : "were") taken out.") }
            else if clean { saved = preset }
        }
    }

    // MARK: Opening and saving

    func new() { show(Preset(firmware: preset.firmware)) }

    /// Opens a preset stored on the unit.
    func open(_ bytes: [UInt8], name: String, slot: Int?) throws {
        var o = try Preset.read(PresetBlob(bytes), name: name, lib)
        o.preset.unitSlot = slot
        show(o.preset, o)
    }
    /// `isHelix`: HX Edit's, not this app's.
    func open(file data: Data, isHelix: Bool = false) throws {
        if isHelix { return try open(helix: data) }
        var o = try Preset.open(data, library: library)
        // the file may be for another build; the unit still runs the one it runs
        o.unknownBlocks += o.preset.adapt(to: lib)
        show(o.preset, o)
    }
    private func open(helix data: Data) throws {
        let o = try Preset.open(helix: data, lib)
        show(o.preset, o)
    }
    var isDragging: Bool { beforeDrag != nil }
    /// The preset the unit plays, in place of this one. `saved`: what its slot holds.
    func take(_ o: Preset.Opened, saved s: Preset?) {
        show(o.preset, o)
        if let s { saved = s }
    }
    /// The same preset, with what was changed on the unit.
    func follow(_ o: Preset.Opened) {
        let name = preset.name
        preset = o.preset
        preset.name = name
        if let p = selectedPlace, preset[p] == nil, let first = preset.places.first(where: { preset[$0] != nil }) { selection = .place(first) }
    }
    /// Shows the expression pedals where they are on the unit: not a change to the preset.
    func movePedals(as unit: Preset) {
        var p = preset
        p.movePedals(as: unit)
        if p != preset { preset = p }
    }
    /// What was changed on the unit, with what is only here kept; false if the two don't go together.
    func takeOver(from old: Preset, to new: Preset) -> Bool {
        var p = preset
        guard p.takeOver(from: old, to: new, lib) else { return false }
        preset = p
        return true
    }
    private func show(_ p: Preset, _ o: Preset.Opened? = nil) {
        replaced()
        beforeDrag = nil
        undoManager?.removeAllActions()
        preset = p
        saved = p
        selection = .place(p.places.first { p[$0] != nil } ?? Place(path: 0, slot: 0))
        notKept = o?.notKept ?? []
        func blocks(_ n: Int) -> String { "\(n) block\(n == 1 ? "" : "s")" }
        if let n = o?.unknownBlocks, n > 0 { notKept.append("\(blocks(n)) the \(p.firmware.label) doesn't have") }
        if let n = o?.skippedBlocks, n > 0 { notKept.append("\(blocks(n)) at places the editor doesn't know") }
        if let n = o?.movedBlocks, n > 0 { say("\(blocks(n)) moved along, so that each place holds one.") }
    }
    func fileData() throws -> Data { try preset.fileData() }
    func markSaved() { saved = preset }
    /// `sent` is on the unit now, in `slot`, as `bytes`.
    func markSent(_ sent: Preset, as bytes: PresetBlob, in slot: Int) {
        if sent.base != bytes { notKept = [] }                  // what couldn't be kept is gone
        var stored = sent
        stored.base = bytes; stored.unitSlot = slot
        if preset == sent { preset = stored }
        saved = stored
    }

    var draft: Draft? { (try? preset.fileData()).map { Draft(preset: $0, saved: try? saved.fileData()) } }
    func restore(_ d: Draft) {
        guard let p = try? Preset.open(d.preset, library: library).preset else { return }
        show(p)
        saved = d.saved.flatMap { try? Preset.open($0, library: library).preset } ?? p
    }
}

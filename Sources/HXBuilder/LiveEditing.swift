import Foundation
import HXCore
import HXUSB
import Observation

/// The editor on the preset the unit plays: knobs and on/off go to the unit as they change, and what is changed on the
/// unit shows in the editor. Anything else has to be applied: stored in the slot, and loaded again.
@MainActor @Observable final class LiveEditing {
    enum State { case off, starting, on }
    private(set) var state = State.off
    /// The slot the unit plays.
    private(set) var slot: Int?
    /// The first change that has to be applied.
    private(set) var waiting: String?
    /// The editor and the unit are on different presets: nothing goes over by itself.
    private(set) var isApart = false
    /// The preset the unit plays has blocks on both paths at the same place. The editor shows them moved along, so the two
    /// are apart until it's applied.
    private(set) var isRearranged = false
    private(set) var problem: String?

    /// Told when the editor follows the unit to a slot.
    @ObservationIgnored var followed: (Int) -> Void = { _ in }
    /// What the unit runs, whatever the editor's preset is for.
    @ObservationIgnored var firmware: () -> Firmware? = { nil }
    /// The editor has something that would be lost if the unit's preset took its place.
    @ObservationIgnored var holdsWork: () -> Bool = { false }
    @ObservationIgnored private let editor: Editor
    @ObservationIgnored private let unit: HXUnit
    @ObservationIgnored private let stored: (Int) -> [UInt8]?
    @ObservationIgnored private var link: LiveLink?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What the unit plays, as far as the editor knows. Nil until it's been compared after a pause.
    @ObservationIgnored private var playing: Preset? { didSet { if knows != (playing != nil) { knows = playing != nil } } }
    /// Whether `playing` is known, for the views.
    private var knows = false
    /// What it played when the pause began.
    @ObservationIgnored private var before: Preset?
    private enum Taking: Equatable { case nothing, whatever, unlessWork, slot(Int) }
    /// What to put in the editor in place of what it has.
    @ObservationIgnored private var taking = Taking.nothing
    @ObservationIgnored private var lastEdit = ContinuousClock.now
    @ObservationIgnored private var isFollowing = false
    @ObservationIgnored let quiet: Duration

    /// `stored`: what a slot held when the unit was read. `quiet`: how long after an edit the unit isn't followed.
    init(editor: Editor, unit: HXUnit, quiet: Duration = .milliseconds(1500), stored: @escaping (Int) -> [UInt8]?) {
        self.editor = editor; self.unit = unit; self.stored = stored; self.quiet = quiet
        editor.changed = { [weak self] in self?.edited() }
        editor.replaced = { [weak self] in self?.replaced() }
    }

    var isOn: Bool { state != .off }
    /// Everything the editor has, the unit plays.
    var isInStep: Bool { state == .on && knows && waiting == nil && !isApart }

    /// The unit is being used for something else, such as reading its captures: what's edited goes over right after.
    var isPaused: Bool { state == .on && !knows && waiting == nil && !isApart }

    // MARK: On and off

    /// Opens what the unit plays. `keepsWork`: what the editor has stays if it would be lost, and the two are apart.
    func start(keepsWork: Bool = false) {
        guard !isOn else { return }
        state = .starting; problem = nil; waiting = nil; isApart = false; isRearranged = false; playing = nil; before = nil
        taking = keepsWork ? .unlessWork : .whatever
        open()
    }
    func stop() async {
        await close()
        state = .off; playing = nil; waiting = nil; isApart = false; isRearranged = false; slot = nil
    }
    /// Closes the session for another one; true if there was one, to `resume`.
    func pause() async -> Bool {
        guard isOn else { return false }
        before = playing ?? before                              // first: an edit while it closes is compared after the pause
        playing = nil
        await close()
        return isOn
    }
    func resume() { if isOn, link == nil { open() } }
    /// Takes what the unit plays, in place of what the editor has.
    func readAgain() { taking = .whatever; problem = nil; link?.seen(nil, in: nil) }
    func clearProblem() { problem = nil }
    func load(_ slot: Int) { taking = .slot(slot); problem = nil; link?.load(slot) }

    private func open() {
        let l = LiveLink(), unit = unit
        link = l
        task = Task {
            do {
                try await unit.session { s in
                    try l.run(on: s) { e in DispatchQueue.main.async { MainActor.assumeIsolated { self.got(e, from: l) } } }
                }
            } catch {
                guard link === l else { return }
                link = nil; state = .off; playing = nil; waiting = nil; isApart = false; isRearranged = false; slot = nil
                problem = "Live editing stopped. \(error.localizedDescription)"
            }
        }
    }
    private func close() async {
        let t = task
        link?.stop()                                            // once what was sent has gone over
        link = nil; task = nil
        await t?.value
    }

    // MARK: From the editor

    private func edited() {
        guard state == .on, !isFollowing, !isApart, var p = playing else { return }
        lastEdit = .now
        guard editor.firmware == firmware() ?? editor.firmware else { isApart = true; return }
        let d = editor.preset.differences(from: &p, editor.lib)
        playing = p; waiting = d.rest
        if !d.live.isEmpty { link?.send(d.live) }
    }
    /// The person opened something else: it stays.
    private func replaced() {
        guard isOn, !isFollowing else { return }
        if taking == .unlessWork { taking = .nothing }
        if state == .on { isApart = true; isRearranged = false }
    }

    // MARK: From the unit

    private func got(_ e: LiveLink.Event, from l: LiveLink) {
        guard l === link else { return }
        switch e {
        case .problem(let why):
            problem = why
            if case .slot = taking { taking = .nothing }
        case .selected(let pos):
            if isInStep, let p = Preset.Place(position: pos), editor.preset[p] != nil { editor.selection = .place(p) }
        case .playing(let entry, let blob, let sends): compare(entry, blob, l, isCurrent: l.isCurrent(after: sends))
        }
    }
    private func takeOver(from old: Preset, to new: Preset) -> Bool {
        isFollowing = true
        defer { isFollowing = false }
        return editor.takeOver(from: old, to: new)
    }
    private func compare(_ entry: PresetEntry, _ blob: PresetBlob, _ l: LiveLink, isCurrent: Bool) {
        let lib = editor.library(firmware() ?? editor.firmware)
        guard let o = try? Preset.read(running: blob, name: entry.name, lib) else {
            if state == .starting { problem = "The editor can't read what the unit plays in \(entry.slot). Pick another preset." }
            return
        }
        var new = o
        new.preset.unitSlot = entry.index
        let moved = o.movedBlocks > 0
        func take() {
            isFollowing = true
            defer { isFollowing = false }
            if entry.index == slot, taking == .nothing, !moved { editor.follow(new) } else {
                let was = stored(entry.index).flatMap { try? PresetBlob($0) }.flatMap { try? Preset.read($0, name: entry.name, lib) }?.preset
                editor.take(new, saved: was)
            }
            slot = entry.index; waiting = nil; problem = nil; state = .on
            isRearranged = moved; isApart = moved
            playing = moved ? nil : new.preset
            taking = moved ? .unlessWork : .nothing             // on to the unit's next preset, unless this one is edited
            l.seen(blob, in: entry.index)
            followed(entry.index)
        }
        switch taking {
        case .whatever: return take()
        case .slot(let s): if s == entry.index { take() }; return
        case .unlessWork:
            if editor.isDragging { return }
            if !holdsWork() { return take() }
            taking = .nothing
        case .nothing: break
        }
        // an edit on its way would come back as a change made on the unit
        guard isCurrent, l.isIdle, !editor.isDragging, .now - lastEdit >= quiet else { return }
        // where the pedals are isn't a change: sent back, it would undo what the pedal just did
        if entry.index == slot, !moved, !isApart {
            isFollowing = true
            editor.movePedals(as: new.preset)
            isFollowing = false
            playing?.movePedals(as: new.preset); before?.movePedals(as: new.preset)
        }
        guard var known = playing else {                        // at the start, or after a pause
            let sameSlot = entry.index == slot || editor.preset.unitSlot == entry.index
            // what was changed during a pause goes over; what was here before the two met doesn't
            let wereTogether = state == .on && !isApart
            // with something that has to be applied, they stay together if the unit's preset is still the one it was
            let isKnown = wereTogether && entry.index == slot && !moved && before.map { takeOver(from: $0, to: new.preset) } == true
            before = nil
            var p = new.preset
            let d = editor.preset.differences(from: &p, lib)
            if entry.index != slot { isRearranged = false }
            slot = entry.index; state = .on
            l.seen(blob, in: entry.index)
            if !moved, editor.firmware == lib.firmware, d.isEmpty || (wereTogether && d.rest == nil && sameSlot) || isKnown {
                playing = p; waiting = d.rest; isApart = false; isRearranged = false
                l.send(d.live)
                followed(entry.index)
            } else { isApart = true }
            return
        }
        if entry.index == slot, new.preset.differences(from: &known, lib).isEmpty { return l.seen(blob, in: entry.index) }
        var p = new.preset
        if waiting != nil, !moved, entry.index == slot, editor.preset.differences(from: &p, lib).isEmpty {      // it was applied
            playing = p; waiting = nil; isApart = false
            return l.seen(blob, in: entry.index)
        }
        if waiting != nil, !isApart, entry.index == slot, !moved, let was = playing, takeOver(from: was, to: new.preset) {
            playing = new.preset
            return l.seen(blob, in: entry.index)
        }
        if waiting != nil || isApart { isApart = true; slot = entry.index; return l.seen(blob, in: entry.index) }
        take()
    }
}

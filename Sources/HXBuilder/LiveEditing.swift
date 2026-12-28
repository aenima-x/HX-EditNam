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
    private(set) var problem: String?

    /// Told when the editor follows the unit to a slot.
    @ObservationIgnored var followed: (Int) -> Void = { _ in }
    @ObservationIgnored private let editor: Editor
    @ObservationIgnored private let unit: HXUnit
    @ObservationIgnored private let stored: (Int) -> [UInt8]?
    @ObservationIgnored private var link: LiveLink?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What the unit plays, as far as the editor knows. Nil until it's been compared after a pause.
    @ObservationIgnored private var playing: Preset?
    private enum Taking: Equatable { case nothing, whatever, slot(Int) }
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
    var isInStep: Bool { state == .on && playing != nil && waiting == nil && !isApart }

    // MARK: On and off

    func start() {
        guard !isOn else { return }
        state = .starting; problem = nil; waiting = nil; isApart = false; playing = nil; taking = .whatever
        open()
    }
    func stop() async {
        await close()
        state = .off; playing = nil; waiting = nil; isApart = false; slot = nil
    }
    /// Closes the session for another one; true if there was one, to `resume`.
    func pause() async -> Bool {
        guard isOn else { return false }
        await close()
        playing = nil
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
                link = nil; state = .off; playing = nil; waiting = nil; isApart = false; slot = nil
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
        let d = editor.preset.differences(from: &p, editor.lib)
        playing = p; waiting = d.rest
        if !d.live.isEmpty { link?.send(d.live) }
    }
    private func replaced() { if state == .on, !isFollowing { isApart = true } }

    // MARK: From the unit

    private func got(_ e: LiveLink.Event, from l: LiveLink) {
        guard l === link else { return }
        switch e {
        case .problem(let why):
            problem = why
            if case .slot = taking { taking = .nothing }
        case .selected(let pos):
            if isInStep, let p = Preset.Place(position: pos), editor.preset[p] != nil { editor.selection = .place(p) }
        case .playing(let entry, let blob): compare(entry, blob, l)
        }
    }
    private func compare(_ entry: PresetEntry, _ blob: PresetBlob, _ l: LiveLink) {
        guard let o = try? Preset.read(running: blob, name: entry.name, editor.lib) else { return }
        guard o.movedBlocks == 0 else {
            Task {
                await stop()
                problem = "\(entry.slot) has blocks on both paths at the same place, which the editor can't show as they are. Send it from here once to rearrange it, then edit it live."
            }
            return
        }
        var new = o
        new.preset.unitSlot = entry.index
        func take() {
            isFollowing = true
            defer { isFollowing = false }
            if entry.index == slot, taking == .nothing { editor.follow(new) } else {
                let was = stored(entry.index).flatMap { try? PresetBlob($0) }.flatMap { try? Preset.read($0, name: entry.name, editor.lib) }?.preset
                editor.take(new, saved: was)
            }
            playing = new.preset; slot = entry.index; taking = .nothing; waiting = nil; isApart = false; state = .on
            l.seen(blob, in: entry.index)
            followed(entry.index)
        }
        switch taking {
        case .whatever: return take()
        case .slot(let s): if s == entry.index { take() }; return
        case .nothing: break
        }
        // an edit on its way would come back as a change made on the unit
        guard l.isIdle, !editor.isDragging, .now - lastEdit >= quiet else { return }
        guard var known = playing else {                        // after a pause
            var p = new.preset
            let d = editor.preset.differences(from: &p, editor.lib), sameSlot = entry.index == slot || editor.preset.unitSlot == entry.index
            slot = entry.index
            l.seen(blob, in: entry.index)
            if d.isEmpty || (d.rest == nil && sameSlot) { playing = p; waiting = nil; isApart = false; l.send(d.live) } else { isApart = true }
            return
        }
        if entry.index == slot, new.preset.differences(from: &known, editor.lib).isEmpty { return l.seen(blob, in: entry.index) }
        if waiting != nil || isApart { isApart = true; slot = entry.index; return l.seen(blob, in: entry.index) }
        take()
    }
}

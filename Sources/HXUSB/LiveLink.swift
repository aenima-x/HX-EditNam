import Foundation
import HXCore
import Synchronization

/// The way into a session that stays open while the preset the unit plays is edited. In such a session the unit stops
/// answering anything but live requests (seen 2026-12-08), so reading or storing presets needs it closed first.
public final class LiveLink: Sendable {
    public enum Event: Sendable {
        /// What the unit plays isn't what was last `seen`. It comes again until it is. `after`: how many times
        /// something had been sent when it was read, for `isCurrent`.
        case playing(PresetEntry, PresetBlob, after: Int)
        /// A block was selected on the unit.
        case selected(position: Int)
        case problem(String)
        /// It didn't take the preset it was sent.
        case refused(String)
    }
    private struct State { var whole: (preset: PresetBlob, slot: Int)?, changes: [LiveChange] = [], load: Int?, isStopped = false, seen: PresetBlob?, seenSlot: Int?, isWorking = false, sends = 0 }
    private let state = Mutex(State())
    /// Knobs turned on the unit are not announced, so what it plays is read this often.
    private let period: Duration

    public init(readingEvery period: Duration = .seconds(1)) { self.period = period }

    public func send(_ new: [LiveChange]) {
        state.withLock { s in
            s.sends += 1
            for c in new { LiveChange.add(c, to: &s.changes) }
        }
    }
    /// Has the unit play this, while it's on this slot. It has every change that still waits.
    public func send(whole preset: PresetBlob, in slot: Int) { state.withLock { $0.sends += 1; $0.whole = (preset, slot); $0.changes = [] } }
    public func load(_ slot: Int) { state.withLock { $0.load = slot; $0.whole = nil; $0.changes = [] } }
    public func stop() { state.withLock { $0.isStopped = true } }
    public func seen(_ b: PresetBlob?, in slot: Int?) { state.withLock { $0.seen = b; $0.seenSlot = slot } }
    /// Nothing was sent since what the unit plays was read: what was read can get to the app after a later change went over.
    public func isCurrent(after sends: Int) -> Bool { state.withLock { $0.sends == sends } }
    /// Nothing is waiting to be sent or being sent.
    public var isIdle: Bool { state.withLock { $0.changes.isEmpty && $0.whole == nil && $0.load == nil && !$0.isWorking } }

    /// Runs until stopped, with every change that was sent before made.
    public func run(on s: UnitSession, _ tell: (Event) -> Void) throws {
        _ = try s.current()                                     // a session's first request only reads (`LeftoverAnswer`)
        /// When to read what it plays, and until when it's on its way to another preset.
        var next = ContinuousClock.now, leaving = next
        while true {
            let isLeaving = .now < leaving
            let (whole, changes, load, stopped, sends) = state.withLock { s in
                if isLeaving { return (nil as (preset: PresetBlob, slot: Int)?, [LiveChange](), nil as Int?, false, s.sends) }
                defer { s.whole = nil; s.changes = []; s.load = nil; s.isWorking = !s.changes.isEmpty || s.load != nil || s.whole != nil }
                return (s.whole, s.changes, s.load, s.isStopped, s.sends)
            }
            func attempt(_ work: () throws -> Void) throws {
                do { try work() } catch USBError.refused(let why) { tell(.problem(why)) }
            }
            if let load { try attempt { try s.load(load) }; next = .now }
            // what was changed in one preset isn't for another that was picked on the unit meanwhile
            if let whole, try s.current().index == whole.slot {
                do { try s.play(whole.preset) } catch USBError.refused(let why) { tell(.refused(why)) }
                next = .now + period
            }
            for c in changes { try attempt { try s.make(c) } }
            state.withLock { $0.isWorking = false }
            if stopped { return }
            if !changes.isEmpty || whole != nil { continue }

            for (kind, data) in try s.announcements() {
                switch kind {
                case 39: if let p = data[98]?.int { tell(.selected(position: p)) }
                case 8: next = .now + .seconds(1); leaving = next       // going to another preset: wait for it
                case 4: next = .now; leaving = next             // it's there
                case 46, 49: next = .now                        // another snapshot; or a block on or off
                default: break
                }
            }
            if .now >= next {
                next = .now + period
                let entry = try s.current(), blob = try PresetBlob(s.runningPreset())
                // while the unit changes presets, one goes before the other
                guard try s.current().index == entry.index else { next = .now + .milliseconds(200); continue }
                if state.withLock({ $0.seen != blob || $0.seenSlot != entry.index }) { tell(.playing(entry, blob, after: sends)) }
            } else { try s.wait(0.03) }
        }
    }
}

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
    }
    private struct State { var changes: [LiveChange] = [], load: Int?, isStopped = false, seen: PresetBlob?, seenSlot: Int?, isWorking = false, sends = 0 }
    private let state = Mutex(State())
    /// Knobs turned on the unit are not announced, so what it plays is read this often.
    private let period: Duration

    public init(readingEvery period: Duration = .seconds(1)) { self.period = period }

    public func send(_ new: [LiveChange]) {
        state.withLock { s in
            s.sends += 1
            for c in new {
                if let i = s.changes.firstIndex(where: { $0.target == c.target }) { s.changes[i] = c } else { s.changes.append(c) }
            }
        }
    }
    public func load(_ slot: Int) { state.withLock { $0.load = slot; $0.changes = [] } }
    public func stop() { state.withLock { $0.isStopped = true } }
    public func seen(_ b: PresetBlob?, in slot: Int?) { state.withLock { $0.seen = b; $0.seenSlot = slot } }
    /// Nothing was sent since what the unit plays was read: what was read can get to the app after a later change went over.
    public func isCurrent(after sends: Int) -> Bool { state.withLock { $0.sends == sends } }
    /// Nothing is waiting to be sent or being sent.
    public var isIdle: Bool { state.withLock { $0.changes.isEmpty && $0.load == nil && !$0.isWorking } }

    /// Runs until stopped, with every change that was sent before made.
    public func run(on s: UnitSession, _ tell: (Event) -> Void) throws {
        _ = try s.current()                                     // a session's first request only reads (`LeftoverAnswer`)
        var next = ContinuousClock.now
        while true {
            let (changes, load, stopped, sends) = state.withLock { s in
                defer { s.changes = []; s.load = nil; s.isWorking = !s.changes.isEmpty || s.load != nil }
                return (s.changes, s.load, s.isStopped, s.sends)
            }
            func attempt(_ work: () throws -> Void) throws {
                do { try work() } catch USBError.refused(let why) { tell(.problem(why)) }
            }
            if let load { try attempt { try s.load(load) }; next = .now }
            for c in changes { try attempt { try s.make(c) } }
            state.withLock { $0.isWorking = false }
            if stopped { return }
            if !changes.isEmpty { continue }

            for (kind, data) in try s.announcements() {
                switch kind {
                case 39: if let p = data[98]?.int { tell(.selected(position: p)) }
                case 8: next = .now + .seconds(1)               // going to another preset: wait for it
                case 4, 49: next = .now                         // it's there; or a block on or off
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

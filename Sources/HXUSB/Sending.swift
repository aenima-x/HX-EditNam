import Foundation
import HXCore

/// A preset on its way to a slot of the unit.
public struct Sending: Sendable {
    public var preset: Preset, library: ModelLibrary
    public var slot: Int
    /// What the person was told the slot holds, nil if it's empty. Nothing is sent when it holds something else.
    public var replacing: [UInt8]?
    /// Whether the unit should play it afterwards.
    public var loads: Bool
    /// An empty preset goes in the slot.
    private(set) var clears = false

    /// Leaves a preset without blocks in the slot, named as the unit names those.
    public static func clearing(_ slot: Int, _ library: ModelLibrary, replacing: [UInt8]?, loads: Bool) -> Sending {
        var s = Sending(Preset(firmware: library.firmware), library, to: slot, replacing: replacing, loads: loads)
        s.clears = true
        return s
    }
    public init(_ preset: Preset, _ library: ModelLibrary, to slot: Int, replacing: [UInt8]?, loads: Bool) {
        self.preset = preset; self.library = library; self.slot = slot; self.replacing = replacing; self.loads = loads
    }
    public var name: String { preset.name.isEmpty ? "New Preset" : preset.name.precomposedStringWithCanonicalMapping }

    public struct Sent: Sendable {
        public let bytes: PresetBlob
        public let loaded: Bool
        /// Why it's stored but not playing.
        public let loadProblem: String?
        public init(bytes: PresetBlob, loaded: Bool, loadProblem: String?) { self.bytes = bytes; self.loaded = loaded; self.loadProblem = loadProblem }
    }
}

extension UnitSession {
    /// Stores the preset and checks it by reading it back. Everything that can go wrong before writing does so with the
    /// unit untouched; `keepCopy` gets what is about to be replaced, and stops it all by throwing.
    public func send(_ s: Sending, keepCopy: ([UInt8]) throws -> Void) throws -> Sending.Sent {
        let there = try preset(at: s.slot)
        guard there == s.replacing else { throw USBError.changed(PresetEntry.slot(s.slot)) }
        func usable(_ b: [UInt8]?) -> PresetBlob? { b.flatMap { try? PresetBlob($0) } }
        // an empty or damaged slot: 1A's settings, as the web page does
        guard let other = try s.preset.base ?? usable(there) ?? usable(preset(at: 0)) else {
            throw USBError.unexpected("Neither \(PresetEntry.slot(s.slot)) nor 1A holds a preset to build on.")
        }
        var irs: [Int: String] = [:]
        if s.preset.usesIRs(s.library) { for ir in try irList() where !ir.md5.isEmpty { irs[ir.slot] = ir.md5 } }
        let bytes = try s.clears ? Preset.empty(on: other, s.library) : s.preset.unitBytes(orOn: other, s.library, irMD5s: irs)
        if let there { try keepCopy(there) }
        try store(bytes, name: s.name, at: s.slot)
        guard s.loads else { return .init(bytes: bytes, loaded: false, loadProblem: nil) }
        do { try load(s.slot) } catch { return .init(bytes: bytes, loaded: false, loadProblem: error.localizedDescription) }
        return .init(bytes: bytes, loaded: true, loadProblem: nil)
    }

    /// Two slots that change places, or a preset that leaves its slot empty: `first` is stored, then `second` where it was. Nothing
    /// is written unless both slots hold what they should. When only the second fails, its preset is still in the copy.
    public func exchange(_ first: Sending, _ second: Sending, keepCopy: (Int, [UInt8]) throws -> Void) throws -> (Sending.Sent, Result<Sending.Sent, Error>) {
        for s in [first, second] { guard try preset(at: s.slot) == s.replacing else { throw USBError.changed(PresetEntry.slot(s.slot)) } }
        let sent = try send(first) { try keepCopy(first.slot, $0) }
        return (sent, Result { try send(second) { try keepCopy(second.slot, $0) } })
    }
}

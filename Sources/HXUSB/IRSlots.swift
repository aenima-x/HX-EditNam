import CryptoKit
import Foundation
import HXCore

extension IREntry {
    public static let slots = 1...128
}

/// What goes in one of the unit's User IR slots: a cabinet's IR, or a capture for NAM A2 Lite, which plays it from there.
public struct SlotCapture: Sendable, Equatable {
    /// NAM's Model knob reaches these.
    public static let slots = 1...21, nameLimit = 60
    public let name: String, samples: [UInt8]
    public init(name: String, samples: [UInt8]) {
        self.name = Self.name(name) ?? "Capture"
        self.samples = samples
    }
    /// As the unit takes it; nil if nothing is left.
    public static func name(_ s: String) -> String? {
        var n = s.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        while n.utf8.count > nameLimit { n.removeLast() }
        return n.isEmpty ? nil : n
    }
    public var md5: String { Self.md5(samples) }
    static func md5(_ b: [UInt8]) -> String { Insecure.MD5.hash(data: b).map { String(format: "%02x", $0) }.joined() }
    public var isNAM: Bool { NAMCapture.isOne(samples) }
    /// With its channel count (sample 2) at 0, which the NAM block refuses.
    var muted: [UInt8] { var s = samples; s.replaceSubrange(8..<12, with: [0, 0, 0, 0]); return s }
}

extension UnitSession {
    public typealias KeepCopy = (IREntry, [UInt8]) throws -> Void

    /// What the slot holds, if it's still what it's thought to: the MD5 `expecting`, "" for nothing.
    private func entry(in slot: Int, expecting: String) throws -> IREntry? {
        let e = try irList().first { $0.slot == slot }
        guard e?.md5 ?? "" == expecting else { throw USBError.refused("IR slot \(slot) isn't what it was when the unit was read, so nothing was written. Read the unit again.") }
        return expecting.isEmpty ? nil : e
    }
    /// The samples of a slot that isn't empty, checked.
    public func samples(of e: IREntry) throws -> [UInt8] {
        let b = try irSamples(in: e.slot)
        guard SlotCapture.md5(b) == e.md5 else { throw USBError.refused("The copy of IR slot \(e.slot) didn't come through whole, so nothing was written.") }
        return b
    }

    /// Stores a capture in a slot a NAM block may be playing. It loads one once, when the first 16 samples change, from
    /// wherever the rest are at that moment, so a capture written over another could load half of each, far too loud. So
    /// first muted, then itself, when all but one sample are in place (web/flasher.js, putNam). For the same reason, a capture
    /// is muted before an IR takes its place.
    ///
    /// `expecting`: the MD5 of what the slot is thought to hold ("" for nothing). `keepCopy` gets what it does hold, first.
    public func store(_ c: SlotCapture, in slot: Int, expecting: String, keepCopy: KeepCopy?) throws {
        precondition(IREntry.slots.contains(slot) && c.samples.count == 8192)
        guard !c.isNAM || SlotCapture.slots.contains(slot) else { throw USBError.refused("NAM A2 Lite only plays slots 1 to \(SlotCapture.slots.upperBound).") }
        let old = try entry(in: slot, expecting: expecting)
        if old?.md5 == c.md5 { return }
        var replaced: SlotCapture?
        if let old, keepCopy != nil || !c.isNAM {
            let b = try samples(of: old)
            try keepCopy?(old, b)
            replaced = SlotCapture(name: old.name, samples: b)
        }
        if isCancelled() { throw USBError.cancelled }
        isStoring = true                                        // not left muted halfway
        defer { isStoring = false }
        if c.isNAM { try storeIR(c.muted, c.name, slot) } else if let replaced, replaced.isNAM { try storeIR(replaced.muted, replaced.name, slot) }
        try storeIR(c.samples, c.name, slot)
    }

    /// Gives what a slot holds another name.
    public func rename(slot: Int, to name: String, expecting: String) throws {
        guard try entry(in: slot, expecting: expecting) != nil, let name = SlotCapture.name(name) else { throw USBError.refused("IR slot \(slot) is empty.") }
        try requestRename(slot, name)
        try waitForIR(slot, "wasn't renamed") { $0?.name == name }
    }
    /// Empties a slot. `keepCopy` gets what it held, first.
    public func remove(slot: Int, expecting: String, keepCopy: KeepCopy) throws {
        guard let old = try entry(in: slot, expecting: expecting) else { return }
        try keepCopy(old, samples(of: old))
        if isCancelled() { throw USBError.cancelled }
        try requestRemoval(slot)
        try waitForIR(slot, "wasn't emptied") { $0?.md5 ?? "" == "" }
    }
}

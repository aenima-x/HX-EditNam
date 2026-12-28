import CryptoKit
import Foundation
import HXCore

/// A capture for one of the unit's User IR slots, where NAM A2 Lite plays it from.
public struct SlotCapture: Sendable, Equatable {
    /// NAM's Model knob reaches these.
    public static let slots = 1...21, nameLimit = 60
    public let name: String, samples: [UInt8]
    public init(name: String, samples: [UInt8]) {
        var n = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        while n.utf8.count > Self.nameLimit { n.removeLast() }
        self.name = n.isEmpty ? "Capture" : n
        self.samples = samples
    }
    public var md5: String { Self.md5(samples) }
    static func md5(_ b: [UInt8]) -> String { Insecure.MD5.hash(data: b).map { String(format: "%02x", $0) }.joined() }
    /// With its channel count (sample 2) at 0, which the NAM block refuses.
    var muted: [UInt8] { var s = samples; s.replaceSubrange(8..<12, with: [0, 0, 0, 0]); return s }
}

extension UnitSession {
    /// Stores a capture in a slot a NAM block may be playing. It loads one once, when the first 16 samples change, from
    /// wherever the rest are at that moment, so a capture written over another could load half of each, far too loud. So
    /// first muted, then itself, when all but one sample are in place (web/flasher.js, putNam).
    ///
    /// `expecting`: the MD5 of what the slot is thought to hold ("" for nothing). `keepCopy` gets what it does hold, first.
    public func store(_ c: SlotCapture, in slot: Int, expecting: String, keepCopy: ((IREntry, [UInt8]) throws -> Void)?) throws {
        precondition(SlotCapture.slots.contains(slot) && c.samples.count == 8192)
        let old = try irList().first { $0.slot == slot }
        guard old?.md5 ?? "" == expecting else { throw USBError.refused("IR slot \(slot) isn't what it was when the unit was read, so nothing was written. Read the unit again.") }
        if old?.md5 == c.md5 { return }
        if let old, !old.md5.isEmpty, let keepCopy {
            let b = try irSamples(in: slot)
            guard SlotCapture.md5(b) == old.md5 else { throw USBError.refused("The copy of IR slot \(slot) didn't come through whole, so nothing was written.") }
            try keepCopy(old, b)
        }
        if isCancelled() { throw USBError.cancelled }
        isStoring = true                                        // not left muted halfway
        defer { isStoring = false }
        try storeIR(c.muted, c.name, slot)
        try storeIR(c.samples, c.name, slot)
    }
}

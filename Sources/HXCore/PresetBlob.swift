import Foundation

public struct PresetError: Error, Equatable, LocalizedError, CustomStringConvertible {
    public let description: String
    public var errorDescription: String? { description }
    init(_ s: String) { description = s }
}

/// A preset as the unit stores it: "l6-helix", a table of section offsets, then one msgpack map
/// (docs/hxedit-preset-format.md). Changes are made on the bytes, so everything not touched stays exactly as the unit
/// wrote it, wide integers included.
public struct PresetBlob: Equatable, Sendable {
    public private(set) var bytes: [UInt8]
    /// Where the preset map starts.
    private var start: Int
    private var table: [UInt32]

    static let magic = Array("l6-helix".utf8)

    /// Whether these bytes start like a preset. A slot the unit scrambled while writing fails this.
    public static func looksValid(_ b: [UInt8]) -> Bool { b.count > 10 && Array(b[1..<9]) == magic }

    public init(_ bytes: [UInt8]) throws {
        let head = try MessagePack.decode(bytes)
        guard let m = head.value.bytes, m.starts(with: Self.magic) else { throw PresetError("not a preset") }
        let t = try MessagePack.decode(bytes, at: head.end)
        guard let tb = t.value.bytes, tb.count % 4 == 0 else { throw PresetError("the preset has no section table") }
        guard try MessagePack.decode(bytes, at: t.end).end == bytes.count else {
            throw PresetError("trailing bytes after the preset map")
        }
        self.bytes = bytes
        start = t.end
        table = stride(from: 0, to: tb.count, by: 4).map { i in
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(tb[i + $1]) << (8 * UInt32($1)) }
        }
    }

    /// The preset map, decoded.
    public func body() throws -> MPValue { try MessagePack.decode(bytes, at: start).value }

    /// The byte range of the node at `path` (map keys and array indices).
    private func range(_ path: [Int]) throws -> Range<Int> {
        var o = start
        for key in path {
            guard let c = try MessagePack.container(bytes, at: o) else { throw Self.missing(path) }
            o = c.first
            switch c.kind {
            case .array(let n):
                guard key >= 0, key < n else { throw Self.missing(path) }
                for _ in 0..<key { o = try MessagePack.decode(bytes, at: o).end }
            case .map(let n):
                var found = false
                for _ in 0..<n {
                    let k = try MessagePack.decode(bytes, at: o)
                    if k.value == .int(key) { o = k.end; found = true; break }
                    o = try MessagePack.decode(bytes, at: k.end).end
                }
                guard found else { throw Self.missing(path) }
            }
        }
        return o..<(try MessagePack.decode(bytes, at: o).end)
    }
    private static func missing(_ path: [Int]) -> PresetError {
        PresetError("no value at \(path.map(String.init).joined(separator: ","))")
    }

    /// Replace the node at `path`, moving the section offsets after it.
    mutating func replace(_ path: [Int], with value: MPValue) throws {
        let r = try range(path), new = MessagePack.encode(value), delta = new.count - r.count
        bytes.replaceSubrange(r, with: new)
        guard delta != 0 else { return }
        table = table.map { Int($0) > r.lowerBound ? UInt32(truncatingIfNeeded: Int($0) + delta) : $0 }
        let tb = table.flatMap { x in (0..<4).map { UInt8(truncatingIfNeeded: x >> (8 * UInt32($0))) } }
        bytes.replaceSubrange(start - tb.count..<start, with: tb)
    }

    /// Change the scalar at `path`, keeping its type and size (the unit writes some integers wide). A whole number its
    /// type can't hold is stored in one that can. (preset-core.js refuses or wraps those, so the web page can't send a
    /// negative whole-number knob that is set per snapshot.)
    mutating func set(_ path: [Int], to value: MPValue) throws {
        let o = try range(path).lowerBound, t = bytes[o]
        let num: Double, on: Bool
        switch value {
        case .bool(let b): num = b ? 1 : 0; on = b
        case .int(let i): num = Double(i); on = i != 0
        case .float(let d): num = d; on = d != 0
        default: throw PresetError("cannot store that at \(path)")
        }
        func put(_ x: UInt64, _ n: Int) {
            for i in 0..<n { bytes[o + 1 + i] = UInt8(truncatingIfNeeded: x >> UInt64(8 * (n - 1 - i))) }
        }
        let int = Int(num.isFinite ? max(-0x8000_0000, min(0xffff_ffff, num)) : 0)
        func whole(_ n: Int, _ fits: ClosedRange<Int>) throws {
            if fits.contains(int) { put(UInt64(bitPattern: Int64(int)), n) } else { try replace(path, with: .int(int)) }
        }
        switch t {
        case 0xca: put(UInt64(Float(num).bitPattern), 4)
        case 0xcb: put(num.bitPattern, 8)
        case 0xc2, 0xc3: bytes[o] = on ? 0xc3 : 0xc2
        case 0xcc: try whole(1, 0...0xff)
        case 0xcd: try whole(2, 0...0xffff)
        case 0xce: try whole(4, 0...0xffff_ffff)
        case 0xd0: try whole(1, -0x80...0x7f)
        case 0xd1: try whole(2, -0x8000...0x7fff)
        case 0xd2: try whole(4, -0x8000_0000...0x7fff_ffff)
        case 0..<0x80, 0xe0...0xff: try replace(path, with: .int(int))
        default: throw PresetError("cannot change \(path) (type 0x\(String(t, radix: 16))) to \(num) in place")
        }
    }
    mutating func set(_ path: [Int], to v: Bool) throws { try set(path, to: .bool(v)) }
    mutating func set(_ path: [Int], to v: Int) throws { try set(path, to: .int(v)) }

    /// Places for the split and merge where there are none: a preset built on one with 0 and 0 left the unit's block
    /// diagram empty and crashed it. HX Edit saves some that way, and so is the one the unit is playing.
    public func withRouting() throws -> PresetBlob {
        var out = self
        for (path, place) in [([0, 22, PresetBuilder.splitPos, 20, 15, 13], 1), ([0, 22, PresetBuilder.mergePos, 20, 17, 13], 10)] {
            let r = try out.range(path)
            if try MessagePack.decode(out.bytes, at: r.lowerBound).value == .int(0) { try out.set(path, to: place) }
        }
        return out
    }
}

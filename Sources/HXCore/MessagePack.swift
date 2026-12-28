import Foundation

/// A value in the unit's dialect of msgpack: the old spec (no str8, no bin), floats always 32-bit when written.
/// Maps keep their key order, which is part of the bytes the unit expects.
public enum MPValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case float(Double)
    case raw([UInt8])
    case array([MPValue])
    case map([MPPair])

    /// An element of an array, or the value under a whole-number key of a map.
    public subscript(_ i: Int) -> MPValue? {
        switch self {
        case .array(let a): a.indices.contains(i) ? a[i] : nil
        case .map(let pairs): pairs.last { $0.key == .int(i) }?.value
        default: nil
        }
    }
    public var array: [MPValue]? { if case .array(let a) = self { a } else { nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var int: Int? { if case .int(let i) = self { i } else { nil } }
    public var bytes: [UInt8]? { if case .raw(let b) = self { b } else { nil } }
    /// A whole or decimal number.
    public var number: Double? {
        switch self {
        case .int(let i): Double(i)
        case .float(let d): d
        default: nil
        }
    }
    /// A raw string as text, up to its first NUL.
    public var text: String? { bytes.map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }

    /// A NUL-terminated string, as the unit stores names and labels.
    public static func cString(_ s: String) -> MPValue { .raw(Array(s.utf8) + [0]) }
    /// This map with another value at a key it has.
    func with(_ key: Int, _ value: MPValue) -> MPValue {
        guard case .map(let pairs) = self else { return self }
        return .map(pairs.map { $0.key == .int(key) ? MPPair(key: $0.key, value: value) : $0 })
    }
    public static func dict(_ pairs: KeyValuePairs<Int, MPValue>) -> MPValue {
        .map(pairs.map { MPPair(key: .int($0.key), value: $0.value) })
    }
}

public struct MPPair: Equatable, Sendable {
    public var key: MPValue, value: MPValue
    public init(key: MPValue, value: MPValue) { self.key = key; self.value = value }
}

public enum MessagePack {
    public struct DecodeError: Error, CustomStringConvertible {
        public let description: String
    }

    // MARK: Encoding

    public static func encode(_ v: MPValue) -> [UInt8] {
        var out: [UInt8] = []
        append(v, to: &out)
        return out
    }

    private static func bigEndian(_ x: Int, _ n: Int, to out: inout [UInt8]) {
        for i in stride(from: 8 * (n - 1), through: 0, by: -8) { out.append(UInt8(truncatingIfNeeded: x >> i)) }
    }

    private static func append(_ v: MPValue, to out: inout [UInt8]) {
        switch v {
        case .null: out.append(0xc0)
        case .bool(let b): out.append(b ? 0xc3 : 0xc2)
        case .int(let x):
            switch x {
            case 0..<128: out.append(UInt8(x))
            case 128..<256: out.append(0xcc); out.append(UInt8(x))
            case 256..<65536: out.append(0xcd); bigEndian(x, 2, to: &out)
            case 65536...: out.append(0xce); bigEndian(x, 4, to: &out)
            case -32..<0: out.append(UInt8(truncatingIfNeeded: x))
            case -128 ..< -32: out.append(0xd0); bigEndian(x, 1, to: &out)
            case -32768 ..< -128: out.append(0xd1); bigEndian(x, 2, to: &out)
            default: out.append(0xd2); bigEndian(x, 4, to: &out)
            }
        case .float(let d):
            out.append(0xca)
            bigEndian(Int(Float(d).bitPattern), 4, to: &out)
        case .raw(let b):
            header(b.count, short: 0xa0, shortLimit: 32, wide: 0xda, to: &out)
            out += b
        case .array(let a):
            header(a.count, short: 0x90, shortLimit: 16, wide: 0xdc, to: &out)
            for x in a { append(x, to: &out) }
        case .map(let pairs):
            header(pairs.count, short: 0x80, shortLimit: 16, wide: 0xde, to: &out)
            for p in pairs { append(p.key, to: &out); append(p.value, to: &out) }
        }
    }

    /// The 32-bit form of each type's header is the 16-bit one's code + 1.
    private static func header(_ n: Int, short: UInt8, shortLimit: Int, wide: UInt8, to out: inout [UInt8]) {
        if n < shortLimit { out.append(short | UInt8(n)) }
        else if n < 65536 { out.append(wide); bigEndian(n, 2, to: &out) }
        else { out.append(wide + 1); bigEndian(n, 4, to: &out) }
    }

    // MARK: Decoding

    /// The value at `start`, and where it ends.
    public static func decode(_ b: [UInt8], at start: Int = 0) throws -> (value: MPValue, end: Int) {
        var r = Reader(b: b, o: start)
        let v = try r.value(depth: 0)
        return (v, r.o)
    }

    /// What a container's header says: how many children, and where the first one starts.
    enum Container { case array(Int), map(Int) }
    static func container(_ b: [UInt8], at o: Int) throws -> (kind: Container, first: Int)? {
        var r = Reader(b: b, o: o)
        let t = try r.byte()
        switch t {
        case 0x80...0x8f: return (.map(Int(t & 15)), r.o)
        case 0x90...0x9f: return (.array(Int(t & 15)), r.o)
        case 0xdc: let n = try r.uint(2); return (.array(n), r.o)
        case 0xdd: let n = try r.uint(4); return (.array(n), r.o)
        case 0xde: let n = try r.uint(2); return (.map(n), r.o)
        case 0xdf: let n = try r.uint(4); return (.map(n), r.o)
        default: return nil
        }
    }

    private struct Reader {
        let b: [UInt8]
        var o: Int

        mutating func byte() throws -> UInt8 {
            guard o >= 0, o < b.count else { throw DecodeError(description: "msgpack: the data ends too soon") }
            defer { o += 1 }
            return b[o]
        }
        mutating func uint(_ n: Int) throws -> Int {
            var x = 0
            for _ in 0..<n { x = x << 8 | Int(try byte()) }
            return x
        }
        mutating func raw(_ n: Int) throws -> MPValue {
            guard n <= b.count - o else { throw DecodeError(description: "msgpack: the data ends too soon") }
            defer { o += n }
            return .raw(Array(b[o..<o + n]))
        }
        mutating func array(_ n: Int, _ depth: Int) throws -> MPValue {
            var a: [MPValue] = []
            for _ in 0..<n { a.append(try value(depth: depth + 1)) }
            return .array(a)
        }
        mutating func map(_ n: Int, _ depth: Int) throws -> MPValue {
            var m: [MPPair] = []
            for _ in 0..<n {
                let k = try value(depth: depth + 1)
                m.append(MPPair(key: k, value: try value(depth: depth + 1)))
            }
            return .map(m)
        }

        mutating func value(depth: Int) throws -> MPValue {
            guard depth < 64 else { throw DecodeError(description: "msgpack: nested too deep") }
            let t = try byte()
            switch t {
            case 0x00...0x7f: return .int(Int(t))
            case 0xe0...0xff: return .int(Int(t) - 256)
            case 0x80...0x8f: return try map(Int(t & 15), depth)
            case 0x90...0x9f: return try array(Int(t & 15), depth)
            case 0xa0...0xbf: return try raw(Int(t & 31))
            case 0xc0: return .null
            case 0xc2: return .bool(false)
            case 0xc3: return .bool(true)
            case 0xca: return .float(Double(Float(bitPattern: UInt32(try uint(4)))))
            case 0xcb:
                let hi = try uint(4), lo = try uint(4)
                return .float(Double(bitPattern: UInt64(hi) << 32 | UInt64(lo)))
            case 0xcc: return .int(try uint(1))
            case 0xcd: return .int(try uint(2))
            case 0xce: return .int(try uint(4))
            case 0xcf, 0xd3: return .int(try uint(8))
            case 0xd0: return .int(Int(Int8(truncatingIfNeeded: try uint(1))))
            case 0xd1: return .int(Int(Int16(truncatingIfNeeded: try uint(2))))
            case 0xd2: return .int(Int(Int32(truncatingIfNeeded: try uint(4))))
            case 0xc4, 0xd9: return try raw(try uint(1))
            case 0xc5, 0xda: return try raw(try uint(2))
            case 0xc6, 0xdb: return try raw(try uint(4))
            case 0xdc: return try array(try uint(2), depth)
            case 0xdd: return try array(try uint(4), depth)
            case 0xde: return try map(try uint(2), depth)
            case 0xdf: return try map(try uint(4), depth)
            default: throw DecodeError(description: "msgpack: type 0x\(String(t, radix: 16)) at \(o - 1)")
            }
        }
    }
}

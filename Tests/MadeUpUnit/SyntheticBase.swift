import HXCore

/// An empty preset in the unit's layout, MADE UP from docs/hxedit-preset-format.md, wide integers included. It isn't a
/// preset read from a unit: presets are their owner's, and none is in the repository.
public func syntheticBase() -> [UInt8] {
    typealias V = MPValue
    /// Integers the unit writes wide are marked here and widened in the bytes afterwards.
    func wide(_ code: UInt8, _ n: Int) -> [UInt8] { [code] + [UInt8](repeating: 0, count: n) }
    func enc(_ v: V) -> [UInt8] { MessagePack.encode(v) }
    func arr(_ items: [[UInt8]]) -> [UInt8] { (items.count < 16 ? [0x90 | UInt8(items.count)] : [0xdc, 0, UInt8(items.count)]) + items.joined() }
    func map(_ items: [(Int, [UInt8])]) -> [UInt8] { [0x80 | UInt8(items.count)] + items.flatMap { enc(.int($0.0)) + $0.1 } }

    let empty = enc(.dict([19: .int(8), 20: .null]))
    let half = V.float(0.5), zero = V.float(0)
    let split = enc(.dict([19: .int(2), 20: .dict([15: .dict([8: .int(257), 13: .int(1), 7: .dict([2: .int(3), 3: .int(3), 4: .array([half, half, .bool(false)])])]), 18: .bool(false)])]))
    let merge = enc(.dict([19: .int(3), 20: .dict([17: .dict([8: .int(151), 13: .int(10), 7: .dict([2: .int(6), 3: .int(6), 4: .array([zero, half, zero, half, .bool(false), zero])])]), 18: .bool(false)])]))
    let places = (0...21).map { p -> [UInt8] in
        switch p {
        case 0: enc(.dict([19: .int(0), 20: .dict([5: .int(1), 7: .dict([2: .int(0), 3: .int(0), 4: .array([])])])]))
        case 10: enc(.dict([19: .int(1), 20: .dict([6: .int(1), 7: .dict([2: .int(2), 3: .int(2), 4: .array([half, zero])])])]))
        case 11: split
        case 21: merge
        default: empty
        }
    }
    let command = V.array([.int(14), .bool(false), .array(Array(repeating: .int(0), count: 7))])
    let snapshot = { (k: Int) in enc(.dict([
        0: .bool(k == 0), 1: .array(Array(repeating: command, count: 12)), 2: .array(Array(repeating: .array([.bool(false), .int(64), .null]), count: 64)),
        3: .array((0...21).map { .array([.null, (1...9).contains($0) || (12...20).contains($0) ? .bool(true) : .null]) }),
        4: .cString("SNAPSHOT \(k + 1)"), 5: .float(120)])) }
    let sections: [(Int, [UInt8])] = [
        (0, map([(21, [0]), (22, arr(places))])),
        (1, enc(.null)),
        (2, map([(0, arr(Array(repeating: wide(0xd1, 2), count: 14))), (1, arr(Array(repeating: arr(Array(repeating: wide(0xcc, 1), count: 7)), count: 14)))])),
        (3, map([(8, arr(Array(repeating: [0xc0], count: 6)))])),
        (4, arr(Array(repeating: [0xc0], count: 11))),
        (5, enc(.dict([16: .float(120)]))),
        (6, [1]),
        (7, enc(.dict([35: .int(0), 36: .cString("F15")]))),
        (10, map([(6, [0]), (8, [0]), (10, arr((0..<4).map(snapshot))), (13, arr(Array(repeating: [0xc3], count: 22)))])),
    ]
    let head = enc(.raw(Array("l6-helix\0".utf8))), start = head.count + 3 + 48
    // section ends, then the map's start
    var ends: [Int] = [], o = start + 1
    for (_, s) in sections { o += 1 + s.count; ends.append(o) }
    let table = (ends + [start, 0, 0]).prefix(12).flatMap { x in (0..<4).map { UInt8(truncatingIfNeeded: x >> (8 * $0)) } }
    return head + enc(.raw(table)) + map(sections)
}

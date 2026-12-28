import HXCore

/// A setting of the unit itself, not of a preset. HX Edit has no page for these, but knows them by these numbers (its
/// table of globals, 3.82) and reads and restores them with its backups. These are true at line level and false at
/// instrument level, as a unit's own screen showed (2026-12-28).
public enum GlobalSetting: Int, CaseIterable, Sendable {
    case inputLevel = 80, outputLevel = 0, sendReturn1 = 2, sendReturn2 = 3

    public var label: String {
        switch self {
        case .inputLevel: "Input Level"
        case .outputLevel: "Output Level"
        case .sendReturn1: "Send/Return 1"
        case .sendReturn2: "Send/Return 2"
        }
    }
}

/// Any value of the unit's own settings. `GlobalSetting` numbers are the System group's.
public struct GlobalValue: Sendable, Equatable {
    /// HX Edit's names, in the unit's order.
    static let groups = ["DSP", "EQ", "System", "Tuner", "L6Link"]
    public let group: String, number: Int, value: String

    static func text(_ v: MPValue) -> String {
        switch v {
        case .bool(let b): "\(b)"
        case .int(let i): "\(i)"
        case .float(let d): "\(d)"
        case .null: "none"
        default: "\(v)"
        }
    }
    /// The unit sends {group: [{number: value}, …]}, and nothing for a group it doesn't have.
    static func all(in v: MPValue) -> [GlobalValue] {
        groups.enumerated().flatMap { g, name in
            (v[g]?.array ?? []).flatMap { item -> [GlobalValue] in
                guard case .map(let pairs) = item else { return [] }
                return pairs.compactMap { p in p.key.int.map { .init(group: name, number: $0, value: text(p.value)) } }
            }
        }
    }
}

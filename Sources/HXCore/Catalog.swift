import Foundation

/// A knob's value: a switch, or a number (whole or decimal, as its parameter says).
public enum KnobValue: Hashable, Sendable, Codable {
    case bool(Bool)
    case number(Double)

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) } else { self = .number(try c.decode(Double.self)) }
    }
    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .bool(let b): try c.encode(b)
        case .number(let x): try c.encode(x)
        }
    }
    /// The value as a number (a switch: 0 or 1).
    public var double: Double { switch self { case .bool(let b): b ? 1 : 0; case .number(let x): x } }
    /// The value as a switch (a number: on unless 0).
    public var isOn: Bool { switch self { case .bool(let b): b; case .number(let x): x != 0 && !x.isNaN } }
    var isNumber: Bool { if case .number = self { true } else { false } }
}

/// What the unit runs: hx-effects-nam-lite's firmware builds (build.py), each adding to the one before. The unit can't be asked
/// which one it has (every build reports the same version), so the person has to say.
public enum Firmware: String, CaseIterable, Codable, Sendable {
    case stock, nam, amps, full
    public var label: String {
        switch self {
        case .stock: "Stock 3.80 firmware"
        case .nam: "NAM firmware"
        case .amps: "NAM + Amps firmware"
        case .full: "NAM + Amps + Effects firmware"
        }
    }
}

/// A model as the firmware's own tables describe it.
public struct FirmwareModel: Codable, Sendable {
    public struct Param: Codable, Sendable {
        public enum Kind: Int, Codable, Sendable { case bool = 1, int = 2, float = 3 }
        public let name: String
        public let type: Kind
        public let slot: Int
        public let `default`: KnobValue
        public let min: KnobValue
        public let max: KnobValue
        public let meta: [String: String]
    }
    public let pid: Int
    public let btype: Int
    public let cost: Double
    public let display: String
    public let category: String
    public let subcategory: String
    public let legacy: Bool
    public let params: [Param]

    /// Block types with rules of their own in a stored preset.
    static let trailsTypes: Set = [8, 9, 13], loopType = 10, irType = 19, cabType = 15
    /// Delays and reverbs store a Trails switch last: the model's own last parameter if it is one, else one more value.
    var hasOwnTrails: Bool {
        params.last.map { $0.type == .bool && ($0.name == "DryThru" || $0.name == "Trails") } ?? false
    }
    var addsTrails: Bool { Self.trailsTypes.contains(btype) && !hasOwnTrails }
}

/// One firmware build's models, in the firmware's order.
public struct FirmwareTable: Sendable {
    public let names: [String]
    public let models: [String: FirmwareModel]
    public let nameByPid: [Int: String]

    init(_ list: [(String, FirmwareModel)]) {
        names = list.map(\.0)
        models = Dictionary(uniqueKeysWithValues: list)
        nameByPid = Dictionary(list.map { ($0.1.pid, $0.0) }, uniquingKeysWith: { a, _ in a })
    }
    public subscript(_ name: String) -> FirmwareModel? { models[name] }
}

/// The model data of every firmware build (Resources/catalog.json, made by Tools/make_catalog_json.js).
public struct Catalog: Sendable {
    public let tables: [Firmware: FirmwareTable]
    let fairCosts: [String: [Double]]
    let realNames: [String: String]
    let cabMenuNames: [String: String]

    private struct File: Decodable {
        struct Entry: Decodable { let name: String, model: FirmwareModel }
        struct Diff: Decodable { let changed: [Entry], removed: [String], order: [String]? }
        let stock: [Entry]
        let nam: Diff, amps: Diff, full: Diff
        let fairCosts: [String: [Double]]
        let realNames: [String: String]
        let cabMenuNames: [String: String]
    }

    public static func bundled() throws -> Catalog {
        guard let url = Bundle.module.url(forResource: "catalog", withExtension: "json") else {
            throw PresetError("the app's model data (catalog.json) is missing")
        }
        return try Catalog(json: Data(contentsOf: url))
    }

    public init(json: Data) throws {
        let f = try JSONDecoder().decode(File.self, from: json)
        var names = f.stock.map(\.name)
        var models = Dictionary(uniqueKeysWithValues: f.stock.map { ($0.name, $0.model) })
        var tables = [Firmware.stock: FirmwareTable(names.map { ($0, models[$0]!) })]
        // each build is stored as its differences from the one before
        for (fw, d) in [(Firmware.nam, f.nam), (.amps, f.amps), (.full, f.full)] {
            for e in d.changed {
                if models.updateValue(e.model, forKey: e.name) == nil { names.append(e.name) }
            }
            for n in d.removed { models[n] = nil }
            names = (d.order ?? names).filter { models[$0] != nil }
            tables[fw] = FirmwareTable(names.map { ($0, models[$0]!) })
        }
        self.tables = tables
        fairCosts = f.fairCosts
        realNames = f.realNames
        cabMenuNames = f.cabMenuNames
    }

    public func table(_ fw: Firmware) -> FirmwareTable { tables[fw]! }
}

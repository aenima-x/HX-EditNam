import Foundation

/// A knob as the editor shows it: a firmware parameter, or one of the two values stored after them (Trails, Mic).
public struct Knob: Sendable, Identifiable {
    public enum Kind: Sendable { case whole, decimal, toggle }
    static let trailsID = "@trails", micID = "@mic"

    public let id: String
    public var name: String
    public var kind: Kind
    public var slot: Int?
    public var displayType = ""
    public var units: String?
    public var min: KnobValue
    public var max: KnobValue
    public var `default`: KnobValue
    public var labels: [Int: String] = [:]
    public var minString: String?, maxString: String?, midString: String?
    /// Set where the stereo version of the model differs.
    public var stereoDefault: KnobValue?, stereoMax: KnobValue?
    public var stereoOnly = false

    public func defaultValue(stereo: Bool) -> KnobValue { stereo ? stereoDefault ?? `default` : `default` }
    public func maximum(stereo: Bool) -> KnobValue { stereo ? stereoMax ?? max : max }
    /// Its slot choice is one of the unit's User IRs.
    public var picksIR: Bool { displayType == "dynamicList" }
    public var isCentred: Bool { ["pan", "blend", "abpan"].contains(displayType) }

    /// Nil for a parameter the unit doesn't show.
    init?(_ p: FirmwareModel.Param) {
        let m = p.meta
        if m["units"] == "Hide" { return nil }
        id = p.name
        name = m["displayName"].flatMap { $0.isEmpty ? nil : $0 } ?? p.name
        slot = p.slot
        displayType = m["displayType"] ?? ""
        units = m["units"]
        min = p.min; max = p.max; `default` = p.default
        switch p.type {
        case .bool:
            kind = .toggle
            min = .bool(false); max = .bool(true); `default` = .bool(p.default.isOn)
            if m["false"] != nil || m["true"] != nil { labels = [0: m["false"] ?? "Off", 1: m["true"] ?? "On"] }
        case .int, .float:
            kind = p.type == .int ? .whole : .decimal
            if !p.default.isNumber || p.default.double.isNaN { `default` = p.min }
            if p.type == .int { for (k, v) in m { if let i = Int(k) { labels[i] = v } } }
            // NAM A2 Lite's Model is a plain list of User IR slots in the firmware: shown like an IR block's choice
            if p.type == .int, p.name == "Index", m["displayName"] == "Model" { displayType = "dynamicList"; labels = [:] }
            func text(_ k: String) -> String? { m[k].flatMap { $0.isEmpty ? nil : $0 } }
            minString = text("valueMinString"); maxString = text("valueMaxString"); midString = text("valueMidString")
        }
    }
    init(id: String, name: String, kind: Kind, displayType: String = "", min: KnobValue, max: KnobValue, default d: KnobValue, labels: [Int: String] = [:]) {
        self.id = id; self.name = name; self.kind = kind; self.displayType = displayType
        self.min = min; self.max = max; self.default = d; self.labels = labels
    }
}

/// The browser's groups, in its order.
public enum ModelGroup: String, CaseIterable, Sendable {
    case distortion = "Distortion", dynamics = "Dynamics", eq = "EQ", modulation = "Modulation", delay = "Delay", reverb = "Reverb",
         pitchSynth = "Pitch/Synth", filter = "Filter", wah = "Wah", amp = "Amp", preamp = "Preamp", cab = "Cab", ir = "IR",
         volumePan = "Volume/Pan", sendReturn = "Send/Return", looper = "Looper"

    init?(category: String) {
        switch category {
        case "distortion": self = .distortion
        case "dynamics": self = .dynamics
        case "eq": self = .eq
        case "modulation": self = .modulation
        case "delay": self = .delay
        case "reverb": self = .reverb
        case "pitch", "synth": self = .pitchSynth
        case "filter": self = .filter
        case "wah": self = .wah
        case "amp": self = .amp
        case "preamp": self = .preamp
        case "cab": self = .cab
        case "ir": self = .ir
        case "volume": self = .volumePan
        case "send", "return", "fxloop": self = .sendReturn
        case "looper": self = .looper
        default: return nil
        }
    }
}

/// A model in the browser: an effect's mono and stereo versions together.
public struct EffectModel: Sendable, Identifiable {
    public let id: String
    public var name: String
    /// Line 6's name, when `name` is the real gear's.
    public var line6Name: String?
    public let group: ModelGroup
    public let monoName: String?, stereoName: String?
    public let blockType: Int
    public let legacy: Bool
    /// Percent of the DSP.
    public let monoLoad: Double?, stereoLoad: Double?
    public let knobs: [Knob]
    /// The first of hx-effects-nam-lite's builds that has it; nil for Line 6's own.
    public let addedBy: Firmware?
    /// One of hx-effects-nam-lite's effects that took the place, and the firmware's name, of one of Line 6's.
    public let takesOver: Bool

    public var hasMono: Bool { monoName != nil }
    public var hasStereo: Bool { stereoName != nil }
    /// Amps and preamps share a limit.
    public var isAmp: Bool { group == .amp || group == .preamp }
    public var isCab: Bool { blockType == FirmwareModel.cabType }
    public func firmwareName(stereo: Bool) -> String? { stereo ? stereoName : monoName }
    public func knob(_ id: String) -> Knob? { knobs.first { $0.id == id } }
    public func load(stereo: Bool) -> Double { (stereo ? stereoLoad ?? monoLoad : monoLoad ?? stereoLoad) ?? 0 }
}

/// The models of one firmware build, as the browser lists them and the preset builder needs them.
public struct ModelLibrary: Sendable {
    /// The firmware's DSP cost units per percent: a preset over about 7,500 units loads with nothing running.
    static let costPerPercent = 75.0
    static let mics = ["57 Dynamic", "409 Dynamic", "421 Dynamic", "30 Dynamic", "20 Dynamic", "121 Ribbon", "160 Ribbon", "4038 Ribbon",
                       "414 Cond", "84 Cond", "67 Cond", "87 Cond", "47 Cond", "112 Dynamic", "12 Dynamic", "7 Dynamic"]

    public let firmware: Firmware
    public let table: FirmwareTable
    public let models: [EffectModel]
    private let byID: [String: Int], byFirmwareName: [String: Int]

    public subscript(_ id: String) -> EffectModel? { byID[id].map { models[$0] } }
    public func model(firmwareName: String) -> EffectModel? { byFirmwareName[firmwareName].map { models[$0] } }

    /// `realNames`: the gear's own names, as hx-effects-nam-lite's builds show them. `lowerCharges`: the DSP costs those builds
    /// give a block. Both default to on, except for stock firmware, which has neither.
    public init(_ catalog: Catalog, firmware: Firmware, realNames: Bool? = nil, lowerCharges: Bool? = nil) {
        let realNames = realNames ?? (firmware != .stock), lowerCharges = lowerCharges ?? (firmware != .stock)
        let table = catalog.table(firmware), stock = catalog.table(.stock)
        self.firmware = firmware
        self.table = table

        struct Group { var base: String, display: String, group: ModelGroup, mono: String? = nil, stereo: String? = nil, only: String? = nil }
        func shownName(_ name: String, _ m: FirmwareModel) -> String {
            // the model data names four cabs "4x12 SoloLead EM": a cab goes by its name in the unit's Cabs menu
            m.category == "cab" ? catalog.cabMenuNames[name] ?? m.display : m.display
        }
        var groups: [Group] = [], index: [String: Int] = [:]
        for name in table.names {
            let fm = table[name]!
            guard let group = ModelGroup(category: fm.category) else { continue }
            let parts = name.firstMatch(of: #/^(.*?)(Mono|Stereo)(V\d+)?$/#)
            let base = parts.map { String($0.1) + ($0.3 ?? "") } ?? name, display = shownName(name, fm)
            // a custom effect takes over a stock model's mono version only: the two names keep them apart
            let key = base + "|" + display
            let g = index[key] ?? groups.count
            if g == groups.count { groups.append(Group(base: base, display: display, group: group)); index[key] = g }
            switch parts?.2 {
            case "Mono": groups[g].mono = name
            case "Stereo": groups[g].stereo = name
            default: groups[g].only = name
            }
        }
        let baseCount = Dictionary(groups.map { ($0.base, 1) }, uniquingKeysWith: +)

        func load(_ name: String?) -> Double? {
            guard let name, let cost = table[name]?.cost else { return nil }
            // only where the catalogue still has the stock cost: a block a build changed keeps its own
            if lowerCharges, let f = catalog.fairCosts[name], f[0] == cost { return f[1] / Self.costPerPercent }
            return cost / Self.costPerPercent
        }

        var out: [EffectModel] = [], taken: Set<String> = []
        for g in groups {
            let mono = g.mono ?? (g.stereo == nil ? g.only : nil), stereo = g.stereo, mainName = (mono ?? stereo)!, main = table[mainName]!
            var id = g.base
            if baseCount[g.base]! > 1, stock[stereo ?? mainName]?.display != g.display { id = mainName }
            if !taken.insert(id).inserted { id = mainName; taken.insert(id) }

            var knobs = main.params.compactMap(Knob.init)
            if mono != nil, let stereo {
                for sk in table[stereo]!.params.compactMap(Knob.init) {
                    if let i = knobs.firstIndex(where: { $0.id == sk.id }) {
                        if sk.default != knobs[i].default { knobs[i].stereoDefault = sk.default }
                        if sk.max != knobs[i].max { knobs[i].stereoMax = sk.max }
                    } else {
                        var k = sk
                        k.stereoOnly = true
                        knobs.append(k)
                    }
                }
            }
            if main.addsTrails {
                knobs.append(Knob(id: Knob.trailsID, name: "Trails", kind: .toggle, min: .bool(false), max: .bool(true), default: .bool(false),
                                  labels: [0: "Off", 1: "On"]))
            }
            if main.btype == FirmwareModel.cabType {
                knobs.insert(Knob(id: Knob.micID, name: "Mic", kind: .whole, displayType: "list", min: .number(0),
                                  max: .number(Double(Self.mics.count - 1)), default: .number(0),
                                  labels: Dictionary(uniqueKeysWithValues: Self.mics.enumerated().map { ($0, $1) })), at: 0)
            }
            let first = Firmware.allCases.first { fw in
                catalog.table(fw)[mainName].map { $0.display == g.display || catalog.cabMenuNames[mainName] == g.display } ?? false
            }
            let real = catalog.realNames[g.display]
            out.append(EffectModel(
                id: id, name: realNames ? real ?? g.display : g.display, line6Name: real == nil ? nil : g.display, group: g.group,
                monoName: mono, stereoName: stereo, blockType: main.btype,
                legacy: [mono, stereo].contains { $0.map { table[$0]!.legacy } ?? false },
                monoLoad: load(mono), stereoLoad: load(stereo), knobs: knobs, addedBy: first == .stock ? nil : first,
                takesOver: stock[mainName].map { $0.display != main.display } ?? false))
        }
        Self.tellApart(&out)
        models = out
        byID = Dictionary(out.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, b in b })
        byFirmwareName = Dictionary(out.enumerated().flatMap { i, m in [m.monoName, m.stereoName].compactMap { $0 }.map { ($0, i) } },
                                    uniquingKeysWith: { _, b in b })
    }

    /// Names the firmware shares between models: the IR blocks are all "IR", and legacy versions repeat a name.
    private static func tellApart(_ models: inout [EffectModel]) {
        for i in models.indices {
            let n = models[i].monoName ?? models[i].stereoName!
            if let m = n.firstMatch(of: #/ImpulseResponse(\d+)(Dual)?/#) { models[i].name = (m.2 != nil ? "Dual IR " : "IR ") + m.1 }
            if let m = n.firstMatch(of: #/LooperOneSwitch(Mono|Stereo)/#) { models[i].name = "1-Switch Looper \(m.1)" }
        }
        var seen: Set<String> = []
        for i in models.indices where !seen.insert(models[i].group.rawValue + "|" + models[i].name).inserted {
            let tail = (models[i].monoName ?? models[i].stereoName!).replacing(#/^[A-Za-z0-9]+_/#, with: "", maxReplacements: 1)
            let mark = if tail.firstMatch(of: #/^(DL4|M13|M9|M5|FM4|MM4|DM4)/#) != nil { String(tail.firstMatch(of: #/^[A-Z]+\d+/#)!.0) }
                else { tail.firstMatch(of: #/_([A-Za-z]+)$/#).map { String($0.1) } ?? "2" }
            models[i].name += " (\(mark))"
        }
    }
}

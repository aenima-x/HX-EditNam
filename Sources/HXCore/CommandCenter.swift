import Foundation

// Command Center: what a footswitch, a pedal or the loading of a snapshot sends, as in the page's own (index.html, CC_TYPES).
// Names, ranges and defaults are the firmware's (docs/hxedit-preset-format.md, "Command Center").

/// One setting of a command. Its place in the list, from 1, is its place in `Preset.Command.values`.
public struct CommandSetting: Sendable {
    public let name: String, `default`: Int, range: ClosedRange<Int>
    /// What each value from the range's first is called, where it isn't a plain number.
    public let choices: [String]?
    /// Its name in an .hlx file; nil where no file seen has it.
    let key: String?

    init(_ name: String, _ range: ClosedRange<Int>, or d: Int = 0, key: String?) { self.name = name; self.default = d; self.range = range; choices = nil; self.key = key }
    init(_ name: String, _ choices: [String], or d: Int = 0, key: String?) { self.name = name; self.default = d; range = 0...choices.count - 1; self.choices = choices; self.key = key }

    public func text(_ v: Int) -> String { choices.flatMap { $0.indices.contains(v) ? $0[v] : nil } ?? String(v) }
}

/// A kind of command. The firmware has one of its own for each kind of source, even where they share a name.
public struct CommandKind: Sendable, Identifiable {
    public enum Source: Sendable { case instant, footswitch, pedal }
    /// The firmware's number for it.
    public let id: Int
    public let name: String, source: Source, settings: [CommandSetting]
    /// Whether a preset saved on a unit has confirmed it.
    public let isChecked: Bool

    init(_ id: Int, _ name: String, _ source: Source, checked: Bool = false, _ settings: [CommandSetting]) {
        self.id = id; self.name = name; self.source = source; self.settings = settings; isChecked = checked
    }

    public static subscript(_ id: Int) -> CommandKind? { all.first { $0.id == id } }

    private static let channels = ["Base"] + (1...16).map(String.init), offable = (0...127).map(String.init) + ["Off"]
    private static let channel = CommandSetting("MIDI Channel", channels, key: "@channel")
    private static let cc = CommandSetting("CC Number", 0...127, key: "@cc"), value = CommandSetting("Value", 0...127, key: "@value")
    private static func latch(_ name: String = "Type", or d: Int = 0, key: String = "@fs_momentary") -> CommandSetting {
        CommandSetting(name, ["Latching", "Momentary"], or: d, key: key)
    }
    private static let bank = [CommandSetting("Bank CC00", offable, key: "@bank0"), CommandSetting("Bank CC32", offable, key: "@bank32"),
                               CommandSetting("Program", offable, key: "@program")]
    private static let noteNames: [String] = (0...127).map { n in
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return names[n % 12] + String(n / 12 - 1)
    }
    private static let note = CommandSetting("Note", noteNames, or: 48, key: "@note")
    private static let message = CommandSetting("Message", ["Stop", "Play", "Forward", "Rewind", "Pause", "Record", "Punch In", "Punch Out"], key: "@message")
    private static let modifiers = (1...3).map { CommandSetting("Modifier \($0)", ["None", "Shift", "Alt", "Ctrl", "Mac/PC"], key: "@modifier\($0)") }
    private static let keys: [String] = {
        var k = ["None"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890".map { String($0) }
        k += ["Enter", "Esc", "Backspace", "Tab", "Space", "-", "=", "[", "]", "\\", "Non-US #", ";", "'", "`", ",", ".", "/", "Caps Lock"]
        k += (1...12).map { "F\($0)" }
        k += ["Print Screen", "Scroll Lock", "Pause", "Insert", "Home", "Page Up", "Delete", "End", "Page Down", "Right Arrow", "Left Arrow", "Down Arrow", "Up Arrow"]
        k += ["Num Lock", "Keypad /", "Keypad *", "Keypad -", "Keypad +", "Keypad Enter"]
        k += "1234567890".map { "Keypad \($0)" }
        return k + ["Keypad .", "Non-US \\", "App", "Power"]
    }()
    private static let keystroke = CommandSetting("Keystroke", keys, key: "@keystroke")
    private static let behaviour = CommandSetting("Behavior", ["Press / Release", "Press / Hold"], key: "@behavior")
    private static let snapshots = ["None", "Next", "Previous", "Snapshot 1", "Snapshot 2", "Snapshot 3", "Snapshot 4"]
    private static let looper = ["None", "Play", "Stop", "Play/Stop", "Record", "Overdub", "Rec/Overdub", "Play Once", "Reverse", "Forward", "Rev/Fwd",
                                 "Half Speed", "Full Speed", "Toggle Speed", "Undo"]
    private static let presets = ["Next", "Previous"] + (0..<128).map { "\($0 / 4 + 1)" + ["A", "B", "C", "D"][$0 % 4] }
    private static let wait = CommandSetting("Wait", (0...20).map { "\($0 * 50) ms" }, key: "@waittime")
    private static let jacks = ["1 (Tip)", "1 (Ring)", "2 (Tip)", "2 (Ring)", "1 (Tip+Ring)", "2 (Tip+Ring)"]

    /// In the order they are offered.
    public static let all: [CommandKind] = [
        .init(15, "HX Snapshot", .footswitch, checked: true, [behaviour, .init("Press", snapshots, or: 3, key: "@press"), .init("Release / Hold", snapshots, or: 3, key: "@relhold")]),
        .init(14, "HX Preset", .footswitch, checked: true, [.init("Preset", presets, key: "@preset")]),
        .init(16, "HX Looper", .footswitch, [behaviour, .init("Press", looper, or: 1, key: "@press"), .init("Release / Hold", looper, key: "@relhold")]),
        .init(1, "MIDI CC", .footswitch, checked: true, [channel, cc, value]),
        .init(2, "CC Toggle", .footswitch, checked: true, [channel, cc, .init("Dim Value", 0...127, key: "@initial"), .init("Lit Value", 0...127, or: 127, key: "@toggle"), latch()]),
        .init(4, "Bank/Program", .footswitch, [channel] + bank),
        .init(5, "Note On", .footswitch, [channel, note, .init("Velocity", 0...127, or: 100, key: "@velocity"), latch("Note Off", or: 1, key: "@noteoff")]),
        .init(6, "MMC", .footswitch, [message]),
        .init(7, "Ext Amp", .footswitch, [.init("Select", jacks, key: "@select"), latch()]),
        .init(12, "Hotkey", .footswitch, checked: true, modifiers + [keystroke, latch()]),

        .init(18, "MIDI CC", .instant, checked: true, [channel, cc, value, wait]),
        .init(19, "Bank/Program", .instant, [channel] + bank + [wait]),
        .init(20, "MMC", .instant, [message, wait]),
        .init(8, "Ext Amp", .instant, [.init("Select", 0...7, key: "@select"), wait]),
        .init(13, "Hotkey", .instant, checked: true, modifiers + [keystroke, wait]),
        .init(17, "HX Looper", .instant, [.init("Function", looper, or: 1, key: nil), wait]),

        .init(3, "MIDI CC", .pedal, [.init("MIDI Channel", channels, key: nil), .init("CC Number", 0...127, key: nil),
                                     .init("Min Value", 0...127, key: nil), .init("Max Value", 0...127, or: 127, key: nil)]),
    ]
}

extension Preset.Command {
    public static let sources = 0..<PresetBuilder.commandSources
    public static func sourceName(_ s: Int) -> String { s < 6 ? "Instant \(s + 1)" : s < 12 ? "Footswitch \(s - 5)" : "EXP \(s - 11)" }
    public static func sourceKind(_ s: Int) -> CommandKind.Source { s < 6 ? .instant : s < 12 ? .footswitch : .pedal }

    /// With the command's defaults in every snapshot.
    public init(source: Int, kind: CommandKind) { self.init(source: source, kind: kind, settings: kind.settings.map(\.default)) }
    init(source: Int, kind: CommandKind, settings: [Int]) {
        var v = Array(repeating: 0, count: PresetBuilder.commandValues)
        for (i, s) in settings.enumerated() { v[i + 1] = s }
        self.init(source: source, type: kind.id, values: Array(repeating: Self.completed(kind.id, v), count: Preset.snapshotCount))
    }
    /// CC Toggle keeps one value more, which the unit doesn't show: its Dim Value, as the unit saves it.
    static func completed(_ type: Int, _ v: [Int]) -> [Int] {
        var v = v
        if type == 2 { v[6] = v[3] }
        return v
    }
    public var kind: CommandKind? { CommandKind[type] }
    /// The unit runs Press and Release on alternate presses, so every other press does nothing (2026-12-21).
    public func pressesInVain(in snapshot: Int) -> Bool { type == 15 && values[snapshot][1] == 0 && values[snapshot][2] != values[snapshot][3] }
}

/// Commands to start from.
public struct CommandExample: Sendable, Identifiable {
    public let name: String, about: String
    let commands: [(source: Int, type: Int, settings: [Int])]
    public var id: String { name }
    /// The first source it uses.
    public var source: Int { commands[0].source }

    public static let all: [CommandExample] = [
        .init(name: "4 Snapshots + 2 Effects", about: "Footswitches 1-4 pick Snapshots 1-4; 5 and 6 are left for effects.",
              commands: (0..<4).map { (6 + $0, 15, [0, 3 + $0, 3 + $0]) }),
        .init(name: "Snapshot Up / Down", about: "Footswitch 1 goes to the next snapshot and Footswitch 4 to the previous one.", commands: [(6, 15, [0, 1, 1]), (9, 15, [0, 2, 2])]),
        .init(name: "Two Snapshots on One Switch", about: "Footswitch 1: tap for Snapshot 1, hold for Snapshot 2.", commands: [(6, 15, [1, 3, 4])]),
        .init(name: "Amp Channel over MIDI", about: "Footswitch 6 sends CC 20 on MIDI channel 1: 0 when dim, 127 when lit.", commands: [(11, 2, [1, 20, 0, 127, 0])]),
        .init(name: "MIDI CC when the Preset Loads", about: "Instant 1 sends CC 7 = 100 on the base MIDI channel when the preset or a snapshot loads.", commands: [(0, 18, [0, 7, 100, 0])]),
    ]
}

extension Preset {
    /// A snapshot has room for the settings of this many.
    public static let commandLimit = 12

    public func command(on source: Int) -> Command? { commands.first { $0.source == source && $0.type != 0 } }

    /// Puts a command on a source, or takes it off. A command wants a footswitch of its own, so the blocks and knobs on it go.
    public mutating func setCommand(_ kind: CommandKind?, on source: Int) throws { try put(kind.map { .init(source: source, kind: $0) }, on: source) }

    private mutating func put(_ c: Command?, on source: Int) throws {
        var all = commands.filter { $0.source != source && $0.type != 0 }
        if let c {
            guard all.count < Self.commandLimit else { throw PresetError("The unit takes at most \(Self.commandLimit) commands per preset.") }
            all.append(c)
            if (6...11).contains(source) { freeSwitch(source - 5) }
        }
        commands = all.sorted { $0.source < $1.source }
    }
    private mutating func freeSwitch(_ f: Int) {
        guard switchUses(f) > 0 else { return }
        for p in places {
            guard var b = self[p] else { continue }
            if b.footswitch == f { b.footswitch = nil }
            b.controllers = b.controllers.filter { if case .range(let s, _, _, _) = $0.value { s.footswitch != f } else { true } }
            self[p] = b
        }
        switches[f - 1] = SwitchLook()
    }
    /// How many blocks and knobs are on footswitch `f`.
    public func switchUses(_ f: Int) -> Int {
        blocks.reduce(0) { n, b in
            n + (b.footswitch == f ? 1 : 0) + b.controllers.values.filter { if case .range(let s, _, _, _) = $0 { s.footswitch == f } else { false } }.count
        }
    }

    /// A setting (from 0) in the current snapshot.
    public mutating func setCommandSetting(_ i: Int, to v: Int, on source: Int) {
        guard let n = commands.firstIndex(where: { $0.source == source }), let s = commands[n].kind?.settings, s.indices.contains(i) else { return }
        commands[n].values[snapshot][i + 1] = min(max(v, s[i].range.lowerBound), s[i].range.upperBound)
        commands[n].values[snapshot] = Command.completed(commands[n].type, commands[n].values[snapshot])
    }
    /// The current snapshot's settings, in the other three as well.
    public mutating func copyCommandsToAllSnapshots() {
        for i in commands.indices { commands[i].values = Array(repeating: commands[i].values[snapshot], count: Self.snapshotCount) }
    }
    public mutating func add(_ e: CommandExample) throws {
        for c in e.commands { try put(.init(source: c.source, kind: CommandKind[c.type]!, settings: c.settings), on: c.source) }
    }
}

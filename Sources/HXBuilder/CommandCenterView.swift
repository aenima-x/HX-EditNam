import HXCore
import SwiftUI

/// What the footswitches, the loading of a snapshot and the pedals send.
struct CommandCenterView: View {
    @Environment(Editor.self) private var editor
    @State private var source = 6
    private let rows = [0..<6, 6..<12, 12..<14]

    var body: some View {
        let p = editor.preset
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Command Center").font(.title3.weight(.semibold))
                    Spacer()
                    Menu("Examples") {
                        ForEach(CommandExample.all) { e in Button(e.name) { add(e) }.help(e.about) }
                    }
                    .fixedSize()
                    Button("Copy to All Snapshots") { editor.edit("Copy Commands") { $0.copyCommandsToAllSnapshots() } }
                        .disabled(p.commands.isEmpty).help("Every command's settings in \(p.snapshotNames[p.snapshot]) go to the other three")
                }
                ForEach(rows, id: \.self) { r in
                    HStack(spacing: 8) {
                        ForEach(r, id: \.self) { tile($0, p) }
                        if r.count < 6 { ForEach(r.count..<6, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) } }
                    }
                }
                Text("Footswitch commands work in Stomp mode. Instant ones are sent when the preset or a snapshot loads. Each snapshot has settings of its own.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .panel()
            detail(p).panel()
        }
        .onAppear { if let c = p.commands.first(where: { $0.type != 0 }) { source = c.source } }
    }

    private func tile(_ s: Int, _ p: Preset) -> some View {
        let c = p.command(on: s), uses = s >= 6 && s < 12 ? p.switchUses(s - 5) : 0, selected = s == source
        let what = c.map { $0.kind?.name ?? "Type \($0.type)" } ?? (uses > 0 ? on(s - 5, p) : "—")
        return Button { source = s } label: {
            VStack(spacing: 3) {
                Text(Preset.Command.sourceName(s).replacing("Footswitch", with: "FS")).font(.caption).foregroundStyle(.secondary)
                Text(what).font(.callout.weight(c == nil ? .regular : .semibold)).foregroundStyle(c == nil ? .secondary : .primary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 4)
            .background(.primary.opacity(c == nil ? 0.05 : 0.13), in: .rect(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel("\(Preset.Command.sourceName(s)): \(what)").accessibilityAddTraits(selected ? .isSelected : [])
    }
    /// The first thing on a footswitch.
    private func on(_ f: Int, _ p: Preset) -> String {
        for b in p.blocks {
            guard let m = editor.lib[b.model] else { continue }
            if b.footswitch == f { return m.name }
            for k in m.knobs { if case .range(let s, _, _, _)? = b.controllers[k.id], s.footswitch == f { return k.name } }
        }
        return "In use"
    }

    @ViewBuilder private func detail(_ p: Preset) -> some View {
        let c = p.command(on: source), uses = source >= 6 && source < 12 ? p.switchUses(source - 5) : 0
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Text(Preset.Command.sourceName(source)).font(.headline)
                Picker("Command", selection: Binding { c?.type ?? 0 } set: { t in editor.edit("Change Command") { try $0.setCommand(CommandKind[t], on: source) } }) {
                    Text("None").tag(0)
                    ForEach(CommandKind.all.filter { $0.source == Preset.Command.sourceKind(source) }) { Text($0.name).tag($0.id) }
                    if let c, c.kind == nil { Text("Type \(c.type)").tag(c.type) }
                }
                .fixedSize()
                if c != nil, source >= 6, source < 12 {
                    let f = source - 6
                    LimitedField(title: "Label on FS\(f + 1)", text: p.switches[f].label ?? "", limit: SwitchLook.labelLimit, bytes: true, canBeEmpty: true) { t in
                        editor.edit("Change Label") { $0.switches[f].label = t.isEmpty ? nil : t }
                    }
                    .frame(width: 170)
                }
                Spacer(minLength: 0)
            }
            if let c, let kind = c.kind {
                Divider()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 12) {
                    ForEach(kind.settings.indices, id: \.self) { i in setting(kind.settings[i], i, c.values[p.snapshot][i + 1]) }
                }
                Text("Settings in \(p.snapshotNames[p.snapshot])").font(.caption).foregroundStyle(.secondary)
                if c.pressesInVain(in: p.snapshot) {
                    note("Set Release to the same snapshot as Press: the unit runs one and then the other, so every other press would do something else.", "exclamationmark.triangle.fill", .orange)
                }
                if !kind.isChecked { note("Not checked on a unit yet: it's as the firmware describes it.", "info.circle", .secondary) }
            } else if uses > 0 {
                note("\(on(source - 5, p))\(uses > 1 ? " and \(uses - 1) more" : "") \(uses > 1 ? "are" : "is") on this switch. A command needs one to itself, so choosing one takes \(uses > 1 ? "them" : "it") off.", "info.circle", .secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private func setting(_ s: CommandSetting, _ i: Int, _ v: Int) -> some View {
        let value = Binding { v } set: { new in editor.edit("Change \(s.name)") { $0.setCommandSetting(i, to: new, on: source) } }
        VStack(alignment: .leading, spacing: 4) {
            Text(s.name).font(.caption).foregroundStyle(.secondary)
            if s.choices != nil {
                Picker(s.name, selection: value) { ForEach(s.range, id: \.self) { Text(s.text($0)).tag($0) } }.labelsHidden()
            } else {
                HStack(spacing: 6) {
                    TextField(s.name, value: value, format: .number).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 64)
                    Stepper(s.name, value: value, in: s.range).labelsHidden()
                    Text("\(s.range.lowerBound)–\(s.range.upperBound)").font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }
    private func note(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(color) }.font(.callout)
    }
    private func add(_ e: CommandExample) {
        editor.edit("Add \(e.name)") { try $0.add(e) }
        source = e.source
        editor.say(e.about)
    }
}

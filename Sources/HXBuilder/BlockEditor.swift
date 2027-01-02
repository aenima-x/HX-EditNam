import HXCore
import SwiftUI

private let grid = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 10)]

/// The selected block, or the split, the merge, the input or the output.
struct SelectionEditor: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        switch editor.selection {
        case .split: FlowEditor(isSplit: true)
        case .merge: FlowEditor(isSplit: false)
        case .input: InputEditor()
        case .output: OutputEditor()
        case .place(let p):
            if let b = editor.preset[p], let m = editor.lib[b.model] { BlockEditor(place: p, block: b, model: m) } else {
                ContentUnavailableView {
                    Label("Path \(p.path == 0 ? "A" : "B"), Place \(p.slot + 1)", systemImage: "plus.square.dashed")
                } description: { Text("Pick a model on the right to put it here, or drag a block to it.") }
                    .frame(maxWidth: .infinity, minHeight: 220).panel()
            }
        }
    }
}

private struct BlockEditor: View {
    @Environment(Editor.self) private var editor
    @Environment(UnitLibrary.self) private var unit
    @Environment(AppController.self) private var app
    let place: Preset.Place, block: Preset.Block, model: EffectModel

    private var knobs: [Knob] {
        let shown = model.knobs.filter { block.stereo || !$0.stereoOnly }
        guard editor.lib.isShortLooper(block), let fm = model.firmwareName(stereo: block.stereo).flatMap({ editor.lib.table[$0] }) else { return shown }
        let kept = Set(fm.params.prefix(4).map(\.name))           // all a preset stores of a looper
        return shown.filter { kept.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            switches
            Divider()
            ForEach(knobs.filter(\.picksIR)) { k in
                HStack(spacing: 12) {
                    SlotMenu(knob: k, value: block.value(k), stereo: block.stereo, slots: slots(for: k)) { editor.set($0, of: k, at: place) }
                    if editor.preset.takesController(k, of: block, editor.lib) { ControllerButton(place: place, block: block, knob: k) }
                }
            }
            LazyVGrid(columns: grid, spacing: 18) {
                ForEach(knobs.filter { !$0.picksIR }) { k in
                    VStack(spacing: 5) {
                        ParameterView(knob: k, value: block.value(k), stereo: block.stereo, color: model.group.color,
                                      set: { editor.set($0, of: k, at: place) }, began: editor.beginDrag, ended: { editor.endDrag("Change \(k.name)") })
                        if editor.preset.takesController(k, of: block, editor.lib) { ControllerButton(place: place, block: block, knob: k) }
                    }
                }
            }
        }
        .panel()
        // tells captures from IRs; not cut short when another block is picked, as it reads the unit
        .task(id: picksIR ? unit.irEntries : nil) { if picksIR { Task { await app.irs.look() } } }
    }
    private var picksIR: Bool { knobs.contains(where: \.picksIR) }
    private func slots(for k: Knob) -> [IRLibrary.Choice]? {
        guard k.picksIR else { return nil }
        return app.irs.choices(nam: editor.lib.isNAMModel(k, of: block), in: Int(k.min.double)...Int(k.maximum(stereo: block.stereo).double), now: Int(block.value(k).double))
    }

    private var header: some View {
        HStack(spacing: 14) {
            ModelIcon(model: model, size: 88, symbolSize: 40).frame(width: 96, height: 96)
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(model.group.color, lineWidth: 2) }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name).font(.title3.weight(.semibold))
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.hasMono && model.hasStereo {
                Picker("Channels", selection: Binding { block.stereo } set: { s in editor.edit(s ? "Make Stereo" : "Make Mono") { try $0.setStereo(s, at: place, editor.lib) } }) {
                    Text("Mono").tag(false)
                    Text("Stereo").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Button("Reset") { editor.reset(place) }.help("Back to the model's defaults")
            Button("Remove", role: .destructive) { editor.remove(place) }
            let on = block.states[editor.preset.snapshot]
            Button { editor.toggle(place) } label: {
                PowerIcon(size: 32, line: 2).foregroundStyle(on ? model.group.color : .secondary)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain).help(on ? "On in this snapshot" : "Off in this snapshot").accessibilityLabel(on ? "Turn off" : "Turn on")
        }
    }
    private var details: String {
        var s = ["Path \(place.path == 0 ? "A" : "B"), place \(place.slot + 1)", model.group.rawValue, "\(percent(model.load(stereo: block.stereo))) DSP"]
        if let l = model.line6Name { s.insert("Line 6: \(l)", at: 1) }
        return s.joined(separator: " · ")
    }

    private var switches: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) { snapshotBypass; pedal }
            HStack(spacing: 18) { footswitch; midi }
        }
        .font(.callout)
    }
    @ViewBuilder private var snapshotBypass: some View {
        Toggle("Snapshots turn it on and off", isOn: Binding { block.snapshotBypass } set: { on in
            editor.edit("Change Snapshot Bypass") { $0.setSnapshotBypass(on, at: place) }
        })
        .help("Off: it stays the same in every snapshot")
    }
    /// Every such preset seen has the block on EXP 1. EXP 2 is in the unit's own menu too, and is stored as it is for a knob.
    @ViewBuilder private var pedal: some View {
        Picker("On/off by pedal", selection: Binding { block.pedal?.source } set: { s in
            editor.edit("Change Pedal") { $0.setPedal(s, at: place) }
        }) {
            Text("None").tag(ControlSource?.none)
            Text("EXP 1").tag(ControlSource?.some(.exp1))
            Text("EXP 2").tag(ControlSource?.some(.exp2))
        }
        .fixedSize().help("The expression pedal turns the block on and off as it leaves the heel, as with a wah. To move a knob with it, click Assign under the knob")
        if let pushed = block.playsPushed(in: editor.preset.snapshot) {
            Picker("On when", selection: Binding { pushed } set: { v in editor.edit("Change Pedal") { $0.setPlaysPushed(v, at: place) } }) {
                Text("Pushed").tag(true)
                Text("At the heel").tag(false)
            }
            .fixedSize().help("Pushed: off at the heel, and on as you push the pedal")
        }
    }
    @ViewBuilder private var footswitch: some View {
        // a menu, as a picker would be as wide as its longest line
        LabeledContent("Footswitch") {
            Menu(block.footswitch.map { "FS\($0)" } ?? "None") {
                Picker("Footswitch", selection: Binding { block.footswitch } set: { f in editor.edit("Change Footswitch") { $0[place]?.footswitch = f } }) {
                    Text("None").tag(Int?.none)
                    ForEach(1...6, id: \.self) { f in
                        Text(editor.title(ofSwitch: f, for: SwitchUse(place: place))).tag(Int?.some(f)).selectionDisabled(editor.preset.command(on: f + 5) != nil)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
            }
        }
        .fixedSize().help("The switch that turns it on and off. The menu says what each one does already")
        if let f = block.footswitch {
            LimitedField(title: "Label on FS\(f)", text: editor.preset.switches[f - 1].label ?? "", limit: SwitchLook.labelLimit, bytes: true, canBeEmpty: true) { t in
                editor.edit("Change Label") { $0.switches[f - 1].label = t.isEmpty ? nil : t }
            }
            .frame(width: 170)
        }
    }
    private var midi: some View {
        Picker("MIDI CC", selection: Binding { block.midiCC } set: { c in editor.edit("Change MIDI CC") { $0[place]?.midiCC = c } }) {
            Text("None").tag(Int?.none)
            ForEach(0...127, id: \.self) { Text("CC \($0)").tag(Int?.some($0)) }
        }
        .fixedSize()
    }
}

/// What moves a knob, and between which values.
private struct ControllerButton: View {
    @Environment(Editor.self) private var editor
    let place: Preset.Place, block: Preset.Block, knob: Knob
    @State private var isOpen = false

    private var controller: Preset.Controller? { block.controllers[knob.id] }
    private var source: ControlSource? {
        switch controller {
        case .snapshots: .snapshots
        case .range(let s, _, _, _): s
        case nil: nil
        }
    }
    private var title: String {
        if case .range(.midi, _, _, let cc) = controller { return "CC \(cc ?? 1)" }
        return source?.label ?? "Assign"
    }

    var body: some View {
        Button { isOpen = true } label: {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "chevron.down").imageScale(.small)
            }
            .font(.caption2).foregroundStyle(source == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            .padding(.horizontal, 7).padding(.vertical, 2.5).background(.quaternary.opacity(0.5), in: .capsule)
        }
        .buttonStyle(.plain).help("Let an expression pedal, a footswitch, the snapshots or MIDI move \(knob.name)").accessibilityLabel("\(knob.name) controller: \(title)")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { form.padding(14).frame(width: 270) }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("\(knob.name) moved by") {
                Menu(source?.label ?? "Nothing") {
                    Picker("\(knob.name) moved by", selection: Binding { source } set: { s in
                        editor.edit("Change Controller") {
                            if let f = s?.footswitch { $0.setSwitch(f, of: knob, at: place, editor.lib) } else { $0.setController(s, of: knob, at: place, editor.lib) }
                        }
                    }) {
                        Text("Nothing").tag(ControlSource?.none)
                        ForEach(ControlSource.allCases, id: \.self) { s in
                            Text(s.footswitch.map { editor.title(ofSwitch: $0, for: SwitchUse(place: place, knob: knob.id)) } ?? s.label).tag(ControlSource?.some(s))
                                .selectionDisabled(s.footswitch.map { editor.preset.command(on: $0 + 5) != nil } ?? false)
                        }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
            }
            switch controller {
            case nil: EmptyView()
            case .snapshots(let v):
                ForEach(v.indices, id: \.self) { i in
                    LabeledContent(editor.preset.snapshotNames[i], value: knob.text(v[i]))
                        .fontWeight(i == editor.preset.snapshot ? .semibold : .regular)
                }
                Text("Pick a snapshot, then turn the knob to set its value there.").font(.caption).foregroundStyle(.secondary)
            case let .range(src, lo, hi, cc):
                if src.footswitch != nil {
                    if knob.kind == .toggle { Text("\(knob.text(lo)) with the switch off, \(knob.text(hi)) with it on").foregroundStyle(.secondary) } else {
                        RangeSlider(title: "Off", knob: knob, stereo: block.stereo, value: lo) { v in editor.edit("Change Controller") { $0.setSwitchValue(v, pressed: false, of: knob, at: place) } }
                        RangeSlider(title: "On", knob: knob, stereo: block.stereo, value: hi) { v in editor.edit("Change Controller") { $0.setSwitchValue(v, pressed: true, of: knob, at: place) } }
                    }
                } else if knob.kind != .toggle {
                    RangeSlider(title: "From", knob: knob, stereo: block.stereo, value: lo) { set(.range(src, min: $0, max: hi, cc: cc)) }
                    RangeSlider(title: "To", knob: knob, stereo: block.stereo, value: hi) { set(.range(src, min: lo, max: $0, cc: cc)) }
                }
                if src == .midi {
                    Picker("CC number", selection: Binding { cc ?? 1 } set: { set(.range(src, min: lo, max: hi, cc: $0)) }) {
                        ForEach(0...127, id: \.self) { Text("\($0)").tag($0) }
                    }
                }
            }
        }
    }
    private func set(_ c: Preset.Controller) { editor.edit("Change Controller") { $0[place]?.controllers[knob.id] = c } }
}

private struct FlowEditor: View {
    @Environment(Editor.self) private var editor
    let isSplit: Bool

    private var values: WritableKeyPath<Preset, [String: KnobValue]> { isSplit ? \.splitValues : \.mergeValues }

    var body: some View {
        let knobs = isSplit ? Preset.splitKnobs : Preset.mergeKnobs, name = isSplit ? "Split" : "Merge", p = editor.preset
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(name, systemImage: isSplit ? "arrow.triangle.branch" : "arrow.triangle.merge").font(.title3.weight(.semibold))
                Spacer()
                if isSplit {
                    Picker("Path B leaves before place", selection: Binding { p.split } set: { n in editor.edit("Move Split") { $0.setRouting(split: n) } }) {
                        ForEach(1...Preset.slots, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .fixedSize()
                } else {
                    Picker("Path B comes back after place", selection: Binding { p.merge } set: { n in editor.edit("Move Merge") { $0.setRouting(merge: n) } }) {
                        ForEach(2...Preset.slots + 1, id: \.self) { Text("\($0 - 1)").tag($0) }
                    }
                    .fixedSize()
                }
                Button("Reset") { editor.edit("Reset \(name)") { $0[keyPath: values] = Dictionary(uniqueKeysWithValues: knobs.map { ($0.id, $0.default) }) } }
            }
            Divider()
            LazyVGrid(columns: grid, spacing: 18) {
                ForEach(knobs) { k in
                    ParameterView(knob: k, value: p[keyPath: values][k.id] ?? k.default, stereo: false, color: .accentColor,
                                  set: { v in editor.edit("Change \(k.name)") { $0[keyPath: values][k.id] = v } },
                                  began: editor.beginDrag, ended: { editor.endDrag("Change \(k.name)") })
                }
            }
            Text(isSplit ? "Balance A and B choose which of the unit's two inputs feeds each path. With one guitar, leave them at Center."
                : "A Level and B Level mix the two paths; Level is the output after the merge.").font(.caption).foregroundStyle(.secondary)
        }
        .panel()
    }
}

/// The output's level and pan, which each preset has.
private struct OutputEditor: View {
    @Environment(Editor.self) private var editor

    var body: some View {
        let knobs = Preset.outputKnobs
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Output", systemImage: "speaker.wave.2").font(.title3.weight(.semibold))
                Spacer()
                GlobalSettingsButton()
                Button("Reset") { editor.edit("Reset Output") { $0.outputValues = Dictionary(uniqueKeysWithValues: knobs.map { ($0.id, $0.default) }) } }
            }
            Divider()
            LazyVGrid(columns: grid, spacing: 18) {
                ForEach(knobs.reversed()) { k in
                    ParameterView(knob: k, value: editor.preset.outputValues[k.id] ?? k.default, stereo: false, color: .accentColor,
                                  set: { v in editor.edit("Change Output \(k.name)") { $0.outputValues[k.id] = v } },
                                  began: editor.beginDrag, ended: { editor.endDrag("Change Output \(k.name)") })
                }
            }
            Text("Level is how loud this preset is, in all its snapshots: use it to make your presets match. Instrument or line level is in Global Settings, for every preset.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .panel()
    }
}

private struct InputEditor: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Input", systemImage: "cable.connector").font(.title3.weight(.semibold))
                Spacer()
                GlobalSettingsButton()
            }
            Divider()
            Text("On the HX Effects, presets have no settings of their own for the input. Instrument or line level is in Global Settings, for every preset. For a noise gate, put one in the first place of the chain: it's under Dynamics.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .panel()
    }
}

private struct GlobalSettingsButton: View {
    @Environment(AppController.self) private var app
    @Environment(UnitLibrary.self) private var unit
    var body: some View { Button("Global Settings…") { app.showsSettings = true }.disabled(!unit.isConnected || unit.isBusy) }
}

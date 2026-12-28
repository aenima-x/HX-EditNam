import HXCore
import SwiftUI

/// What each footswitch does, its label, its colour, and whether it stays where it's pressed.
struct SwitchesView: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    @State var selected = 1

    var body: some View {
        let p = editor.preset
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Footswitches").font(.title3.weight(.semibold))
                if let photo = Artwork.shared.unitPhoto, let rings = Artwork.shared.unitRings { unit(photo, rings, p).frame(maxWidth: .infinity) } else {
                    HStack(spacing: 8) { ForEach(1...6, id: \.self) { tile($0, p) } }
                }
                Text("One switch can do several things at once: turn blocks on and off, and move knobs between two values. Up to \(Preset.switchLimit) on each.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .panel()
            detail(p).panel()
        }
    }

    /// The unit's picture, with what the preset has on each switch: its screen and its ring.
    private func unit(_ photo: NSImage, _ rings: NSImage, _ p: Preset) -> some View {
        let s = 540 / photo.size.width, size = CGSize(width: photo.size.width * s, height: photo.size.height * s)
        return ZStack {
            Image(nsImage: photo).resizable().interpolation(.high)
            ForEach(1...6, id: \.self) { f in
                let (what, uses, isUsed) = look(f, p), at = Self.places[f - 1], on = f == selected
                let screen = CGRect(x: at.screen.x * s, y: at.screen.y * s, width: 148.5 * s, height: 38 * s), ring = CGPoint(x: at.ring.x * s, y: at.ring.y * s)
                let isLit = isUsed && p.switches[f - 1].colour != 11, isOn = isOn(uses, p)
                if isLit {
                    color(f, uses, p).mask { Image(nsImage: rings).resizable().interpolation(.high) }
                        .clipShape(Path(ellipseIn: CGRect(x: ring.x, y: ring.y, width: 0, height: 0).insetBy(dx: -32 * s, dy: -32 * s)))
                        .opacity(isOn ? 1 : 0.4).shadow(color: color(f, uses, p).opacity(isOn ? 0.7 : 0), radius: 7)
                }
                if isUsed {
                    Text(what).font(.system(size: 19 * s, weight: .semibold)).fontWidth(.condensed).minimumScaleFactor(0.6).lineLimit(1)
                        .foregroundStyle(Color(red: 0.84, green: 0.93, blue: 1).opacity(isOn ? 1 : 0.5))
                        .frame(width: screen.width - 10 * s).position(x: screen.midX, y: screen.midY)
                }
                Text("FS\(f)").font(.system(size: 13 * s, weight: .medium)).foregroundStyle(.white.opacity(0.55)).position(x: ring.x - 52 * s, y: ring.y)
                Button { selected = f } label: {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(on ? 0.07 : 0.001))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2) }
                }
                .buttonStyle(.plain).frame(width: screen.width + 18 * s, height: ring.y + 40 * s - screen.minY).position(x: screen.midX, y: (screen.minY - 8 * s + ring.y + 32 * s) / 2)
                .help("Footswitch \(f)").accessibilityLabel("Footswitch \(f): \(what)").accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(width: size.width, height: size.height)
    }
    /// Where the picture has each switch's screen (its corner) and ring (its middle).
    private static let places: [(screen: CGPoint, ring: CGPoint)] = [
        (.init(x: 53.5, y: 151.5), .init(x: 128, y: 255)), (.init(x: 241, y: 151.5), .init(x: 315, y: 254)), (.init(x: 428.5, y: 151.5), .init(x: 501, y: 254)),
        (.init(x: 56, y: 353.5), .init(x: 131.5, y: 454.5)), (.init(x: 241.5, y: 353.5), .init(x: 315.5, y: 453.5)), (.init(x: 428.5, y: 353.5), .init(x: 501, y: 453)),
    ]
    /// Dim on the unit when every block it turns on is off in the snapshot.
    private func isOn(_ uses: [SwitchUse], _ p: Preset) -> Bool {
        let blocks = uses.filter { $0.knob == nil }.compactMap { p[$0.place] }
        return blocks.isEmpty || blocks.contains { $0.states[p.snapshot] }
    }
    private func look(_ f: Int, _ p: Preset) -> (what: String, uses: [SwitchUse], isUsed: Bool) {
        let uses = p.uses(ofSwitch: f, editor.lib), command = p.command(on: f + 5)
        let what = p.switches[f - 1].label ?? command.map { $0.kind?.name ?? "Command" } ?? (uses.count > 1 ? "Multiple (\(uses.count))" : uses.first.map { name($0, p) } ?? "—")
        return (what, uses, command != nil || !uses.isEmpty)
    }

    /// Without the picture.
    private func tile(_ f: Int, _ p: Preset) -> some View {
        let (what, uses, isUsed) = look(f, p), on = f == selected
        return Button { selected = f } label: {
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(isUsed ? color(f, uses, p) : .secondary.opacity(0.25)).frame(width: 9, height: 9)
                    Text("FS\(f)").font(.caption).foregroundStyle(.secondary)
                }
                Text(what).font(.callout.weight(isUsed ? .semibold : .regular)).foregroundStyle(isUsed ? .primary : .secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 46).padding(.horizontal, 4)
            .background(.primary.opacity(isUsed ? 0.13 : 0.05), in: .rect(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel("Footswitch \(f): \(what)").accessibilityAddTraits(on ? .isSelected : [])
    }
    private func name(_ u: SwitchUse, _ p: Preset) -> String {
        guard let m = editor.model(at: u.place) else { return "?" }
        return u.knob.map { m.knob($0)?.name ?? $0 } ?? m.name
    }
    /// The one picked, or what goes with the first block on the switch.
    private func color(_ f: Int, _ uses: [SwitchUse], _ p: Preset) -> Color {
        if let c = p.switches[f - 1].colour, c != 0 { return Self.color(c) }
        return uses.first.flatMap { editor.model(at: $0.place)?.group.color } ?? .secondary
    }
    static func color(_ n: Int) -> Color {
        switch n {
        case 1: .white
        case 2: .red
        case 3: Color(red: 1, green: 0.35, blue: 0)
        case 4: Color(red: 1, green: 0.62, blue: 0.2)
        case 5: .yellow
        case 6: .green
        case 7: Color(red: 0.2, green: 0.9, blue: 0.8)
        case 8: .blue
        case 9: Color(red: 0.55, green: 0.3, blue: 1)
        case 10: Color(red: 1, green: 0.4, blue: 0.75)
        default: .black
        }
    }

    @ViewBuilder private func detail(_ p: Preset) -> some View {
        let f = selected, uses = p.uses(ofSwitch: f, editor.lib), command = p.command(on: f + 5), look = p.switches[f - 1]
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Text("Footswitch \(f)").font(.headline)
                Spacer(minLength: 0)
                if command == nil { addMenu(f, p) } else { Button("Go to Commands") { app.tab = .commands } }
            }
            if command != nil || !uses.isEmpty {
                HStack(spacing: 18) {
                    LabeledContent("Label") {
                        LimitedField(title: "The unit's own", text: look.label ?? "", limit: SwitchLook.labelLimit, bytes: true, canBeEmpty: true) { t in
                            editor.edit("Change Label") { $0.switches[f - 1].label = t.isEmpty ? nil : t }
                        }
                        .frame(width: 170).id(f)
                    }
                    Picker("Color", selection: Binding { look.colour ?? 0 } set: { c in editor.edit("Change Color") { $0.switches[f - 1].colour = c == 0 ? nil : c } }) {
                        ForEach(SwitchLook.colours.indices, id: \.self) { Text(SwitchLook.colours[$0]).tag($0) }
                        if let c = look.colour, !SwitchLook.colours.indices.contains(c) { Text("Color \(c)").tag(c) }
                    }
                    .fixedSize()
                    if command == nil {
                        Picker("Type", selection: Binding { look.momentary } set: { m in editor.edit("Change Switch Type") { $0.switches[f - 1].momentary = m } }) {
                            Text("Latching").tag(false)
                            Text("Momentary").tag(true)
                        }
                        .fixedSize().help("Latching: each press changes it. Momentary: only while it's held down")
                    }
                    Spacer(minLength: 0)
                }
            }
            Divider()
            if let command {
                Text("It sends a command (\(command.kind?.name ?? "type \(command.type)")), which needs the switch to itself.").foregroundStyle(.secondary)
            } else if uses.isEmpty {
                Text(p.blocks.isEmpty ? "Add blocks to the chain first." : "Nothing is on this switch. Add a block's on/off, or one of its knobs.").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 10) { ForEach(uses, id: \.self) { u in row(u, p); if u != uses.last { Divider() } } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ u: SwitchUse, _ p: Preset) -> some View {
        if let b = p[u.place], let m = editor.lib[b.model] {
            HStack(spacing: 12) {
                ModelIcon(model: m, size: 32, symbolSize: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.name).fontWeight(.medium).lineLimit(1)
                    Text(u.knob.map { m.knob($0)?.name ?? $0 } ?? "On / Off").font(.callout).foregroundStyle(m.group.color)
                }
                .frame(width: 170, alignment: .leading)
                if let id = u.knob, let k = m.knob(id), case .range(_, let lo, let hi, _)? = b.controllers[id] {
                    if k.kind == .toggle { Text("\(k.text(lo)) with the switch off, \(k.text(hi)) with it on").foregroundStyle(.secondary) } else {
                        VStack(spacing: 4) {
                            RangeSlider(title: "Off", knob: k, stereo: b.stereo, value: lo) { v in editor.edit("Change Footswitch Value") { $0.setSwitchValue(v, pressed: false, of: k, at: u.place) } }
                            RangeSlider(title: "On", knob: k, stereo: b.stereo, value: hi) { v in editor.edit("Change Footswitch Value") { $0.setSwitchValue(v, pressed: true, of: k, at: u.place) } }
                        }
                        .frame(maxWidth: 360)
                    }
                }
                Spacer(minLength: 0)
                Button("Take It off the Switch", systemImage: "xmark.circle.fill") { editor.edit("Change Footswitch") { $0.remove(u) } }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Take it off the switch")
            }
        }
    }

    private func addMenu(_ f: Int, _ p: Preset) -> some View {
        Menu("Add") {
            ForEach(p.places.filter { p[$0] != nil }, id: \.self) { at in
                if let b = p[at], let m = editor.lib[b.model] {
                    Menu(m.name) {
                        Button("On / Off" + (b.footswitch.map { " (on FS\($0))" } ?? "")) { editor.edit("Change Footswitch") { $0[at]?.footswitch = f } }.disabled(b.footswitch == f)
                        let knobs = m.knobs.filter { (b.stereo || !$0.stereoOnly) && p.takesController($0, of: b, editor.lib) }
                        if !knobs.isEmpty { Divider() }
                        ForEach(knobs) { k in
                            let now = Self.source(b.controllers[k.id])
                            Button(k.name + (now.map { " (on \($0.label))" } ?? "")) { editor.edit("Change Footswitch") { $0.setSwitch(f, of: k, at: at, editor.lib) } }.disabled(now?.footswitch == f)
                        }
                    }
                }
            }
        }
        .fixedSize().disabled(p.blocks.isEmpty || p.switchUses(f) >= Preset.switchLimit).help("A block's on/off, or one of its knobs. What it's on now is said beside it, and it leaves that")
    }
    private static func source(_ c: Preset.Controller?) -> ControlSource? {
        switch c {
        case .snapshots: .snapshots
        case .range(let s, _, _, _): s
        case nil: nil
        }
    }
}

/// One end of what moves a knob.
struct RangeSlider: View {
    @Environment(Editor.self) private var editor
    let title: String, knob: Knob, stereo: Bool, value: KnobValue
    let set: (KnobValue) -> Void
    var body: some View {
        let lo = knob.min.double, hi = max(lo + 0.0001, knob.maximum(stereo: stereo).double)
        HStack {
            Text(title).font(.callout).frame(width: 38, alignment: .leading)
            Slider(value: Binding { min(hi, max(lo, value.double)) } set: { set(.number(knob.kind == .whole ? $0.rounded() : $0)) }, in: lo...hi) {
                if $0 { editor.beginDrag() } else { editor.endDrag("Change Controller") }
            }
            .labelsHidden().accessibilityLabel(title)
            Text(knob.text(value)).font(.callout.monospacedDigit()).frame(width: 70, alignment: .trailing).lineLimit(1)
        }
    }
}

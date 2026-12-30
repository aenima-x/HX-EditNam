import HXCore
import SwiftUI

/// What each footswitch does, its label, its colour, and whether it stays where it's pressed.
struct SwitchesView: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor

    var body: some View {
        let p = editor.preset
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Footswitches").font(.title3.weight(.semibold))
                if let photo = Artwork.shared.unitPhoto, let rings = Artwork.shared.unitRings { UnitPicture(photo: photo, rings: rings).frame(maxWidth: .infinity) } else {
                    HStack(spacing: 8) { ForEach(1...6, id: \.self) { tile($0, p) } }
                }
                Text("One switch can do several things at once: turn blocks on and off, and move knobs between two values. Up to \(Preset.switchLimit) on each.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .panel()
            detail(p).panel()
        }
    }

    /// Without the picture.
    private func tile(_ f: Int, _ p: Preset) -> some View {
        let look = editor.look(ofSwitch: f), what = look.what, isUsed = look.isUsed, on = f == app.footswitch
        return Button { app.footswitch = f } label: {
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(isUsed ? look.color : .secondary.opacity(0.25)).frame(width: 9, height: 9)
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
        let f = app.footswitch, uses = p.uses(ofSwitch: f, editor.lib), command = p.command(on: f + 5), look = p.switches[f - 1]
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
                    ColourMenu(footswitch: f)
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

/// The colours a footswitch can have, each with a dot of it.
struct ColourMenu: View {
    @Environment(Editor.self) private var editor
    let footswitch: Int
    var body: some View {
        let i = footswitch - 1, now = editor.preset.switches[i].colour
        Picker("Color", selection: Binding { now ?? 0 } set: { c in editor.edit("Change Color") { $0.switches[i].colour = c == 0 ? nil : c } }) {
            ForEach(SwitchLook.colours.indices, id: \.self) { c in
                Label { Text(SwitchLook.colours[c]) } icon: { Image(nsImage: Self.swatch(c == 0 ? editor.look(ofSwitch: footswitch, automatic: true).color : c == 11 ? nil : SwitchesView.color(c))) }.tag(c)
            }
            if let c = now, !SwitchLook.colours.indices.contains(c) { Text("Color \(c)").tag(c) }
        }
        .labelStyle(.titleAndIcon).fixedSize()
    }
    /// A dot of the colour, an empty one for none. A picture, since menus draw symbols in the text's colour.
    static func swatch(_ c: Color?) -> NSImage {
        let i = NSImage(size: .init(width: 12, height: 12), flipped: false) { r in
            let dot = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            if let c { NSColor(c).setFill(); dot.fill() }
            NSColor.gray.withAlphaComponent(c == nil ? 1 : 0.6).setStroke(); dot.stroke()      // white shows on white too
            return true
        }
        i.isTemplate = false
        return i
    }
}

extension Editor {
    /// What a footswitch shows: its label or what it does, and its colour: the one picked, or what goes with the first block on it
    /// (always that one if `automatic`).
    func look(ofSwitch f: Int, automatic: Bool = false) -> (what: String, isUsed: Bool, color: Color, isLit: Bool, isOn: Bool) {
        let p = preset, uses = p.uses(ofSwitch: f, lib), command = p.command(on: f + 5), look = p.switches[f - 1]
        func name(_ u: SwitchUse) -> String {
            guard let m = model(at: u.place) else { return "?" }
            return u.knob.map { m.knob($0)?.name ?? $0 } ?? m.name
        }
        let what = look.label ?? command.map { $0.kind?.name ?? "Command" } ?? (uses.count > 1 ? "Multiple (\(uses.count))" : uses.first.map(name) ?? "—")
        let color = if !automatic, let c = look.colour, c != 0 { SwitchesView.color(c) } else { uses.first.flatMap { model(at: $0.place)?.group.color } ?? .secondary }
        let isUsed = command != nil || !uses.isEmpty, blocks = uses.filter { $0.knob == nil }.compactMap { p[$0.place] }
        // dim on the unit when every block it turns on is off in the snapshot
        return (what, isUsed, color, isUsed && look.colour != 11, blocks.isEmpty || blocks.contains { $0.states[p.snapshot] })
    }

    /// A footswitch in a menu that puts `mine` on one, with what is on it besides: "FS2 “Solo” – TC 2290 Mix, Hiwatt DR103 + 1 more".
    func title(ofSwitch f: Int, for mine: SwitchUse) -> String {
        let p = preset, all = p.uses(ofSwitch: f, lib), others = all.filter { $0 != mine }
        let head = "FS\(f)" + (p.switches[f - 1].label.map { " “\($0)”" } ?? "")
        if let c = p.command(on: f + 5) { return "\(head) – \(c.kind?.name ?? "Command")" }
        if others.isEmpty { return all.isEmpty ? "\(head) – Empty" : head }
        let names = others.prefix(2).map { u in
            guard let m = model(at: u.place) else { return "?" }
            return u.knob.map { "\(m.name) \(m.knob($0)?.name ?? $0)" } ?? m.name
        }
        return "\(head) – \(names.joined(separator: ", "))" + (others.count > 2 ? " + \(others.count - 2) more" : "")
    }
}

/// Line 6's picture of the unit, with what the preset has on each switch: its screen and its ring. A click picks one.
struct UnitPicture: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    let photo: NSImage, rings: NSImage
    @State private var hovered: Int?

    static let size = CGSize(width: 540, height: 365)
    /// Points of the view for each pixel of the picture, which is 760 wide.
    private static let s = size.width / 760
    /// Where the picture has each switch's screen (its corner) and ring (its middle).
    private static let places: [(screen: CGPoint, ring: CGPoint)] = [
        (.init(x: 53.5, y: 151.5), .init(x: 128, y: 255)), (.init(x: 241, y: 151.5), .init(x: 315, y: 254)), (.init(x: 428.5, y: 151.5), .init(x: 501, y: 254)),
        (.init(x: 56, y: 353.5), .init(x: 131.5, y: 454.5)), (.init(x: 241.5, y: 353.5), .init(x: 315.5, y: 453.5)), (.init(x: 428.5, y: 353.5), .init(x: 501, y: 453)),
    ]
    /// Where a click picks a switch: a third of the row, up to its neighbours, not only what is drawn.
    static func area(_ f: Int) -> CGRect {
        let column = CGFloat((f - 1) % 3), top = f < 4
        return CGRect(x: (34 + 187 * column) * s, y: (top ? 134 : 336) * s, width: 187 * s, height: (top ? 202 : 178) * s)
    }

    var body: some View {
        ZStack {
            Image(nsImage: photo).resizable().interpolation(.high)
            ForEach(1...6, id: \.self) { drawing($0) }
        }
        .allowsHitTesting(false)                                // each light is as large as the picture
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) { ForEach(1...6, id: \.self) { button($0) } }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
    @ViewBuilder private func drawing(_ f: Int) -> some View {
        let s = Self.s, look = editor.look(ofSwitch: f), at = Self.places[f - 1], on = f == app.footswitch
        let screen = CGRect(x: at.screen.x * s, y: at.screen.y * s, width: 148.5 * s, height: 38 * s), ring = CGPoint(x: at.ring.x * s, y: at.ring.y * s)
        let outline = CGRect(x: screen.minX - 9 * s, y: screen.minY - 9 * s, width: screen.width + 18 * s, height: ring.y + 41 * s - screen.minY)
        if on || hovered == f {
            RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.07))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.white.opacity(0.3)), lineWidth: on ? 2 : 1) }
                .frame(width: outline.width, height: outline.height).position(x: outline.midX, y: outline.midY)
        }
        if look.isLit {
            look.color.mask { Image(nsImage: rings).resizable().interpolation(.high) }
                .clipShape(Path(ellipseIn: CGRect(origin: ring, size: .zero).insetBy(dx: -32 * s, dy: -32 * s)))
                .opacity(look.isOn ? 1 : 0.4).shadow(color: look.color.opacity(look.isOn ? 0.7 : 0), radius: 7)
        }
        if look.isUsed {
            Text(look.what).font(.system(size: 19 * s, weight: .semibold)).fontWidth(.condensed).minimumScaleFactor(0.6).lineLimit(1)
                .foregroundStyle(Color(red: 0.84, green: 0.93, blue: 1).opacity(look.isOn ? 1 : 0.5))
                .frame(width: screen.width - 10 * s).position(x: screen.midX, y: screen.midY)
        }
        Text("FS\(f)").font(.system(size: 13 * s, weight: .medium)).foregroundStyle(.white.opacity(0.55)).position(x: ring.x - 52 * s, y: ring.y)
    }
    private func button(_ f: Int) -> some View {
        let r = Self.area(f)
        return Button { app.footswitch = f } label: { Color.clear.frame(width: r.width, height: r.height).contentShape(.rect) }
            .buttonStyle(.plain)
            .onHover { inside in if inside { hovered = f } else if hovered == f { hovered = nil } }
            .accessibilityLabel("Footswitch \(f): \(editor.look(ofSwitch: f).what)").accessibilityAddTraits(f == app.footswitch ? .isSelected : [])
            .offset(x: r.minX, y: r.minY)
    }
}

/// One end of what moves a knob.
struct RangeSlider: View {
    @Environment(Editor.self) private var editor
    let title: String, knob: Knob, stereo: Bool, value: KnobValue
    let set: (KnobValue) -> Void
    @State private var typing: Typing?
    var body: some View {
        let lo = knob.min.double, hi = max(lo + 0.0001, knob.maximum(stereo: stereo).double)
        HStack {
            Text(title).font(.callout).frame(width: 38, alignment: .leading)
            Slider(value: Binding { min(hi, max(lo, value.double)) } set: { set(.number(knob.kind == .whole ? $0.rounded() : $0)) }, in: lo...hi) {
                if $0 { editor.beginDrag() } else { editor.endDrag("Change Controller") }
            }
            .labelsHidden().accessibilityLabel(title)
            ValueText(knob: knob, value: value, stereo: stereo, typing: $typing, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                      alignment: .trailing, set: set)
                .frame(width: 76)
        }
    }
}

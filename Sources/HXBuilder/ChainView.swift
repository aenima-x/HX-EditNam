import HXCore
import SwiftUI

/// The signal chain: path A above, path B below it, with the split and the merge.
struct ChainView: View {
    @Environment(Editor.self) private var editor
    private static let height: CGFloat = 244, columns = 11.0
    static let rowY: [CGFloat] = [62, 166]
    /// The split or the merge while it's dragged: the chain shows where it would go, and it goes there when it's let go.
    private struct Moving: Equatable { var isSplit: Bool, to: Int }
    @State private var moving: Moving?
    @State private var hovered: Editor.Selection?

    private func moved(_ m: Moving?, _ p: Preset) -> Preset {
        var p = p
        if let m { if m.isSplit { p.setRouting(split: m.to) } else { p.setRouting(merge: m.to) } }
        return p
    }
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width / Self.columns, p = moved(moving, editor.preset)
            let splitX = w * CGFloat(p.split), mergeX = w * CGFloat(p.merge), hasB = p.rows[1].contains { $0 != nil }
            ZStack(alignment: .topLeading) {
                Canvas { g, _ in
                    let line = StrokeStyle(lineWidth: 2, lineCap: .round, dash: hasB ? [] : [4, 5])
                    g.stroke(Path { $0.move(to: .init(x: w * 0.5, y: Self.rowY[0])); $0.addLine(to: .init(x: w * 10.5, y: Self.rowY[0])) },
                             with: .style(.tertiary), lineWidth: 2)
                    var b = Path()
                    b.move(to: .init(x: splitX, y: Self.rowY[0]))
                    b.addLine(to: .init(x: splitX, y: Self.rowY[1]))
                    b.addLine(to: .init(x: mergeX, y: Self.rowY[1]))
                    b.addLine(to: .init(x: mergeX, y: Self.rowY[0]))
                    g.stroke(b, with: .style(hasB ? .tertiary : .quaternary), style: line)
                }
                end(.input, "IN", "Input").position(x: w * 0.5, y: Self.rowY[0])
                end(.output, "OUT", "Output").position(x: w * 10.5, y: Self.rowY[0])
                let k = Preset.outputKnobs[1], level = p.outputValues[k.id] ?? k.default
                if level != k.default {
                    Text(k.text(level)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).fixedSize().position(x: w * 10.5, y: Self.rowY[0] + 35).allowsHitTesting(false)
                }
                ForEach(p.places, id: \.self) { place in
                    PlaceView(place: place, width: w).position(x: w * (CGFloat(place.slot) + 1.5), y: Self.rowY[place.path] + PlaceView.height / 2 - 25)
                }
                // over the places, which fill the rows
                junction(.split, p, w, hasB).position(x: splitX, y: (Self.rowY[0] + Self.rowY[1]) / 2)
                junction(.merge, p, w, hasB).position(x: mergeX, y: (Self.rowY[0] + Self.rowY[1]) / 2)
                if moving != nil {
                    Text(alongside(p)).font(.caption.weight(.medium)).lineLimit(1).padding(.horizontal, 9).padding(.vertical, 3)
                        .background(.tint.opacity(0.3), in: .capsule).fixedSize().frame(width: geo.size.width).position(x: geo.size.width / 2, y: 12)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: Self.height)
    }
    private func end(_ s: Editor.Selection, _ text: String, _ name: String) -> some View {
        let isSelected = editor.selection == s
        return Button { editor.selection = s } label: {
            Text(text).font(.caption.weight(.semibold)).foregroundStyle(isSelected ? .primary : .secondary).frame(width: 44, height: 44)
                .background(.background, in: .rect(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isSelected ? 2 : 1) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain).help(s == .output ? "The preset's level and pan" : "The input's settings")
        .accessibilityLabel(name).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    /// What path A has between the split and the merge: it plays at the same time as path B.
    private func alongside(_ p: Preset) -> String {
        let names = (p.split - 1..<p.merge - 1).compactMap { p.rows[0][$0] }.compactMap { editor.lib[$0.model]?.name }
        return names.isEmpty ? "Nothing on path A plays alongside path B" : "Alongside path B: " + names.joined(separator: ", ")
    }
    /// The split or the merge: its circle on path A and its line down to path B. Click it for its knobs, drag it sideways.
    private func junction(_ s: Editor.Selection, _ p: Preset, _ w: CGFloat, _ hasB: Bool) -> some View {
        let isSplit = s == .split, name = isSplit ? "Split" : "Merge", at = isSplit ? p.split : p.merge, drop = Self.rowY[1] - Self.rowY[0]
        let isMoving = moving?.isSplit == isSplit, isLit = isMoving || (hovered == s && hasB && moving == nil), radius: CGFloat = 13
        /// The gap between places nearest to where it was plus what the mouse moved.
        func to(_ dx: CGFloat) -> Int { (isSplit ? editor.preset.split : editor.preset.merge) + Int((dx / w).rounded()) }
        func go(to n: Int) { editor.edit("Move \(name)") { if isSplit { $0.setRouting(split: n) } else { $0.setRouting(merge: n) } } }
        return ZStack(alignment: .top) {
            if isLit { Capsule().fill(.tint).frame(width: 3, height: drop).offset(y: radius) }
            Circle().fill(.background).stroke(editor.selection == s || isLit ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary), lineWidth: 2.5)
                .overlay { if isLit { Image(systemName: "arrow.left.and.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tint) } }
                .frame(width: isLit ? 20 : 15, height: isLit ? 20 : 15).frame(height: radius * 2)
        }
        .frame(width: 22, height: hasB ? drop + radius * 2 : radius * 2, alignment: .top)
        // with path B empty there's nothing to move: its first block puts them around it
        .overlay {
            JunctionMouse(canMove: hasB, moved: { moving = Moving(isSplit: isSplit, to: to($0)) },
                          ended: { d in moving = nil; if let d { go(to: to(d)) } else { editor.selection = s } })
        }
        .onHover { if $0 { hovered = s } else if hovered == s { hovered = nil } }
        .help(hasB ? (isSplit ? "Where path B leaves path A" : "Where path B comes back") + ": drag it sideways, or click it for its knobs" : "\(name): its place and its knobs")
        .accessibilityElement().accessibilityLabel(name).accessibilityValue(isSplit ? "before place \(at)" : "after place \(at - 1)")
        .accessibilityAddTraits(editor.selection == s ? [.isButton, .isSelected] : .isButton).accessibilityAction { editor.selection = s }
        .accessibilityAdjustableAction { d in if hasB { go(to: at + (d == .increment ? 1 : -1)) } }
        .frame(height: drop + radius * 2, alignment: .top)
    }
}

/// The mouse on the split or the merge, from AppKit as on the knobs: the places around it would take it from a gesture.
private struct JunctionMouse: NSViewRepresentable {
    var canMove: Bool
    /// How far to the right of where it was pressed. `ended` gets nil after a click.
    var moved: (CGFloat) -> Void, ended: (CGFloat?) -> Void

    final class Surface: NSView {
        var mouse: JunctionMouse? { didSet { if mouse?.canMove != oldValue?.canMove { window?.invalidateCursorRects(for: self) } } }
        private var startX: CGFloat?, isMoving = false
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func resetCursorRects() { if mouse?.canMove == true { addCursorRect(bounds, cursor: .resizeLeftRight) } }
        override func mouseDown(with e: NSEvent) { startX = e.locationInWindow.x; isMoving = false }
        override func mouseDragged(with e: NSEvent) {
            guard let x = startX, mouse?.canMove == true, isMoving || abs(e.locationInWindow.x - x) > 3 else { return }
            isMoving = true
            mouse?.moved(e.locationInWindow.x - x)
        }
        override func mouseUp(with e: NSEvent) {
            guard let x = startX else { return }
            startX = nil
            mouse?.ended(isMoving ? e.locationInWindow.x - x : nil)
        }
    }
    func makeNSView(context _: Context) -> Surface { let v = Surface(); v.mouse = self; return v }
    func updateNSView(_ v: Surface, context _: Context) { v.mouse = self }
}

/// A power button's ring and sign, drawn together: the system's sign is placed by whole pixels, which on a display that isn't
/// Retina leaves it to one side of the ring.
struct PowerIcon: View {
    let size: CGFloat, line: CGFloat
    var body: some View {
        Canvas { g, s in
            let c = CGPoint(x: s.width / 2, y: s.height / 2), r = size * 0.22
            g.stroke(Path(ellipseIn: CGRect(origin: .zero, size: s).insetBy(dx: line / 2, dy: line / 2)), with: .foreground, lineWidth: line)
            g.stroke(Path { $0.addArc(center: c, radius: r, startAngle: .degrees(-50), endAngle: .degrees(230), clockwise: false) }, with: .foreground, style: .init(lineWidth: line, lineCap: .round))
            g.stroke(Path { $0.move(to: .init(x: c.x, y: c.y - r * 1.3)); $0.addLine(to: .init(x: c.x, y: c.y - r * 0.1)) }, with: .foreground, style: .init(lineWidth: line, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

/// What is dragged onto a place: a block from another one, or a model or a favorite from the browser.
enum Dragged {
    case block(Preset.Place), model(String, stereo: Bool), favorite(UUID)
    var text: String {
        switch self {
        case .block(let p): "hx-place:\(p.path):\(p.slot)"
        case .model(let id, let stereo): "hx-model:\(stereo ? 1 : 0):\(id)"
        case .favorite(let id): "hx-favorite:0:\(id)"
        }
    }
    init?(_ s: String) {
        let f = s.split(separator: ":", maxSplits: 2).map(String.init)
        guard f.count == 3, let n = Int(f[1]), (0...1).contains(n) else { return nil }
        switch f[0] {
        case "hx-place":
            guard let slot = Int(f[2]), (0..<Preset.slots).contains(slot) else { return nil }
            self = .block(.init(path: n, slot: slot))
        case "hx-model": self = .model(f[2], stereo: n == 1)
        case "hx-favorite":
            guard let id = UUID(uuidString: f[2]) else { return nil }
            self = .favorite(id)
        default: return nil
        }
    }
}

private struct PlaceView: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    let place: Preset.Place, width: CGFloat
    /// The icon's 50, the name and the power button.
    static let height: CGFloat = 100
    @State private var isTarget = false
    @State private var isKeeping = false

    private var selected: Bool { editor.selection == .place(place) }
    private var taken: Bool { editor.preset[Preset.Place(path: 1 - place.path, slot: place.slot)] != nil }

    var body: some View {
        Group {
            if let b = editor.preset[place], let m = editor.lib[b.model] {
                VStack(spacing: 0) {
                    block(b, m).frame(width: width, height: 74, alignment: .top).contentShape(.rect)
                        .onTapGesture { editor.selection = .place(place) }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { editor.toggle(place) })
                        .contextMenu { Button("Add to Favorites…", systemImage: "star") { isKeeping = true } }
                        .popover(isPresented: $isKeeping, arrowEdge: .bottom) { FavoriteForm(block: b, name: m.name) }
                    power(b, m)                                 // outside of what selects the block
                }
                .accessibilityAction(named: "Add to Favorites") { isKeeping = true }
                .accessibilityAction(named: b.states[editor.preset.snapshot] ? "Turn Off" : "Turn On") { editor.toggle(place) }
            } else {
                Button { editor.selection = .place(place) } label: {
                    empty.frame(width: width, height: Self.height, alignment: .top).contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(taken)
            }
        }
        .dropDestination(for: String.self) { items, _ in
            switch items.first.flatMap(Dragged.init) {
            case .block(let from): editor.move(from, to: place)
            case .model(let id, let stereo):
                guard let m = editor.lib[id] else { return false }
                editor.put(m, stereo: stereo, at: place)
            case .favorite(let id):
                guard let f = app.favorites.items.first(where: { $0.id == id }) else { return false }
                editor.put(f, at: place)
            case nil: return false
            }
            return true
        } isTargeted: { isTarget = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { editor.selection = .place(place) }
    }
    private var label: String {
        let on = editor.preset[place].map { $0.states[editor.preset.snapshot] ? "" : ", off" } ?? ""
        return "Path \(place.path == 0 ? "A" : "B"), place \(place.slot + 1): \(editor.model(at: place)?.name ?? (taken ? "used on the other path" : "empty"))\(on)"
    }

    private func block(_ b: Preset.Block, _ m: EffectModel) -> some View {
        let on = b.states[editor.preset.snapshot], shape = RoundedRectangle(cornerRadius: 11)
        return VStack(spacing: 7) {
            ModelIcon(model: m, size: 42, symbolSize: 20)
                .frame(width: 50, height: 50)
                .background(.primary.opacity(0.13), in: shape).background(.background, in: shape)   // black amps show on it
                .overlay { shape.strokeBorder(m.group.color, style: .init(lineWidth: selected ? 3 : 2, dash: on ? [] : [4, 3])) }
                .shadow(color: selected ? m.group.color.opacity(0.7) : .clear, radius: 7)
                .overlay(alignment: .topTrailing) { if let f = b.footswitch { badge("FS\(f)").offset(x: 12, y: -7) } }
                .overlay(alignment: .bottomTrailing) { if b.stereo { badge("ST").offset(x: 9, y: 6) } }
                .opacity(on ? 1 : 0.5)
            Text(m.name).font(.caption).lineLimit(1).foregroundStyle(on ? .primary : .secondary).padding(.horizontal, 3)
        }
        .background { if isTarget { RoundedRectangle(cornerRadius: 11).fill(.tint.opacity(0.25)) } }
        .help(m.name + (on ? "" : " (off in this snapshot)"))
        .draggable(Dragged.block(place).text) { ModelIcon(model: m, size: 42, symbolSize: 24).padding(6).environment(editor) }
    }
    /// Turns the block on and off without selecting it. The place's whole width answers.
    private func power(_ b: Preset.Block, _ m: EffectModel) -> some View {
        let on = b.states[editor.preset.snapshot]
        return Button { editor.toggle(place) } label: {
            PowerIcon(size: 20, line: 1.5).foregroundStyle(on ? m.group.color : .secondary).background(on ? m.group.color.opacity(0.2) : .clear, in: .circle)
                .frame(width: width, height: Self.height - 74).contentShape(.rect)
        }
        .buttonStyle(.plain).help(on ? "Turn off \(m.name)" : "Turn on \(m.name)")
    }
    private func badge(_ s: String) -> some View {
        Text(s).font(.system(size: 9, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1.5)
            .background(.background, in: .rect(cornerRadius: 4)).overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.separator) }
    }
    @ViewBuilder private var empty: some View {
        let size: CGFloat = selected || isTarget ? 24 : 16
        Circle().fill(.background).stroke(selected || isTarget ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary), lineWidth: 2)
            .overlay { if selected || isTarget { Image(systemName: "plus").font(.caption.bold()).foregroundStyle(.tint) } }
            .frame(width: size, height: size).frame(height: 50)
            .opacity(taken ? 0 : place.path == 1 && !selected && !isTarget ? 0.5 : 1)
            .help(taken ? "" : "Empty: pick a model to put here, or drop a block")
    }
}

import HXCore
import SwiftUI

/// The signal chain: path A above, path B below it, with the split and the merge.
struct ChainView: View {
    @Environment(Editor.self) private var editor
    private static let height: CGFloat = 216, rowY: [CGFloat] = [62, 158], columns = 11.0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width / Self.columns, p = editor.preset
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
                end("IN").position(x: w * 0.5, y: Self.rowY[0])
                end("OUT").position(x: w * 10.5, y: Self.rowY[0])
                junction(.split, "Split").position(x: splitX, y: Self.rowY[0])
                junction(.merge, "Merge").position(x: mergeX, y: Self.rowY[0])
                ForEach(p.places, id: \.self) { place in
                    PlaceView(place: place, width: w).position(x: w * (CGFloat(place.slot) + 1.5), y: Self.rowY[place.path] + 13)
                }
            }
        }
        .frame(height: Self.height)
    }
    private func end(_ s: String) -> some View {
        Text(s).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 44, height: 44)
            .background(.background, in: .rect(cornerRadius: 9)).overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.separator) }
    }
    private func junction(_ s: Editor.Selection, _ name: String) -> some View {
        Button { editor.selection = s } label: {
            Circle().fill(.background).stroke(editor.selection == s ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary), lineWidth: 2.5)
                .frame(width: 15, height: 15).padding(5).contentShape(.circle)
        }
        .buttonStyle(.plain).help("\(name): its place and its knobs").accessibilityLabel(name)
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
    @State private var isTarget = false
    @State private var isKeeping = false

    private var selected: Bool { editor.selection == .place(place) }
    private var taken: Bool { editor.preset[Preset.Place(path: 1 - place.path, slot: place.slot)] != nil }

    var body: some View {
        Group {
            if let b = editor.preset[place], let m = editor.lib[b.model] {
                block(b, m).frame(width: width, height: 76, alignment: .top).contentShape(.rect)
                    .onTapGesture { editor.selection = .place(place) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { editor.toggle(place) })
                    .contextMenu { Button("Add to Favorites…", systemImage: "star") { isKeeping = true } }
                    .popover(isPresented: $isKeeping, arrowEdge: .bottom) { FavoriteForm(block: b, name: m.name) }
                    .accessibilityAction(named: "Add to Favorites") { isKeeping = true }
            } else {
                Button { editor.selection = .place(place) } label: {
                    empty.frame(width: width, height: 76, alignment: .top).contentShape(.rect)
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

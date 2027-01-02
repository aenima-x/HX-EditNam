import HXCore
import SwiftUI

struct ModelBrowser: View {
    enum Channel: String, CaseIterable { case all = "All", mono = "Mono", stereo = "Stereo", legacy = "Legacy" }
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    @State var showsFavorites = false
    @State private var group = ModelGroup.distortion
    @State private var channel = Channel.all
    @State private var search = ""

    private var query: String { search.trimmingCharacters(in: .whitespaces) }
    private var onlyFavorites: Bool { showsFavorites && query.isEmpty }
    private var favorites: [Favorites.Item] {
        let q = query
        if q.isEmpty { return showsFavorites ? app.favorites.items : [] }
        return app.favorites.items.filter { i in [i.name, editor.lib[i.block.model]?.name ?? ""].contains { $0.localizedCaseInsensitiveContains(q) } }
    }
    private var models: [EffectModel] {
        let q = query
        if onlyFavorites { return [] }
        let found = editor.lib.models.filter { m in
            let fits = switch channel {
            case .all: true
            case .mono: !m.legacy && m.hasMono
            case .stereo: !m.legacy && m.hasStereo
            case .legacy: m.legacy
            }
            return fits && (q.isEmpty ? m.group == group : [m.name, m.line6Name ?? "", m.group.rawValue].contains { $0.localizedCaseInsensitiveContains(q) })
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 10) {
            TextField("Search all models", text: $search).textFieldStyle(.roundedBorder)
            Button { showsFavorites = true; search = "" } label: {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(.yellow).frame(width: 18)
                    Text("Favorites").font(.callout)
                    Spacer(minLength: 0)
                    if !app.favorites.items.isEmpty { Text("\(app.favorites.items.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(onlyFavorites ? .yellow.opacity(0.22) : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityAddTraits(onlyFavorites ? .isSelected : [])
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 3) {
                ForEach(ModelGroup.allCases.filter { g in editor.lib.models.contains { $0.group == g } }, id: \.self) { g in
                    let on = search.isEmpty && !showsFavorites && g == group
                    Button { group = g; showsFavorites = false; search = "" } label: {
                        HStack(spacing: 6) {
                            GroupIcon(group: g, size: 12).frame(width: 18)
                            Text(g.rawValue).font(.callout).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(on ? g.color.opacity(0.22) : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if !onlyFavorites { Picker("Models", selection: $channel) { ForEach(Channel.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden() }
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(favorites) { FavoriteRow(item: $0) }
                    ForEach(models) { row($0) }
                    if onlyFavorites {
                        if favorites.isEmpty {
                            Text("Right-click a block in the chain to keep it here with its settings.")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 30).padding(.horizontal, 10)
                        }
                    } else if models.isEmpty, favorites.isEmpty { Text("No models match.").foregroundStyle(.secondary).padding(.top, 30) }
                }
            }
        }
        .padding(12)
        .background { SidebarMaterial().ignoresSafeArea() }
    }

    private func row(_ m: EffectModel) -> some View {
        let stereo = channel == .stereo, place = editor.selectedPlace
        let why = place.flatMap { editor.preset.fitProblem(Preset.Block(m, stereo: stereo), at: $0, editor.lib) }
        return Button {
            if let place { editor.put(m, stereo: stereo, at: place) } else { editor.say("Pick a place in the chain first.") }
        } label: {
            HStack(spacing: 6) {
                ModelIcon(model: m, size: 26, symbolSize: 13)
                Text(m.name).lineLimit(1)
                Spacer()
                Text(percent(m.load(stereo: stereo && m.hasStereo))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2).padding(.horizontal, 6).contentShape(.rect).opacity(why == nil ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .help(why ?? [m.line6Name.map { "Line 6: \($0)" }, m.addedBy == nil ? nil : "Added by hx-effects-nam-lite's firmware"].compactMap { $0 }.joined(separator: "\n"))
        .draggable(Dragged.model(m.id, stereo: stereo).text) { Label(m.name, systemImage: m.group.symbol).padding(8) }
    }
}

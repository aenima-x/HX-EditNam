import Foundation
import HXCore
import Observation
import SwiftUI

/// Blocks kept with their settings, to use again in any preset. They are the app's own, in a file on this Mac: the unit's
/// aren't read or changed.
@MainActor @Observable final class Favorites {
    struct Failure: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }
    struct Item: Identifiable, Equatable { let id: UUID; var name: String, firmware: Firmware, block: Preset.Block }
    /// `preset`: a preset file with only the block in it, so it is read back as those are.
    private struct Saved: Codable { var id: UUID, name: String, preset: Data }

    private(set) var items: [Item] = []
    @ObservationIgnored private let file: URL?
    /// What this build of the app couldn't read, which goes back to the file as it was.
    @ObservationIgnored private var unread: [Saved] = []
    /// The file is there but can't be read: it isn't written over.
    @ObservationIgnored private var isDamaged = false
    private static let place = Preset.Place(path: 0, slot: 0)

    init(file: URL? = nil, library: (Firmware) -> ModelLibrary) {
        self.file = file
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        guard let d = try? Data(contentsOf: file), let all = try? JSONDecoder().decode([Saved].self, from: d) else { isDamaged = true; return }
        for s in all {
            if let p = try? Preset.open(s.preset, library: library).preset, let b = p[Self.place] {
                items.append(Item(id: s.id, name: s.name, firmware: p.firmware, block: b))
            } else { unread.append(s) }
        }
        sort()
    }

    static func clean(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    func named(_ name: String) -> Item? { items.first { $0.name.localizedCaseInsensitiveCompare(Self.clean(name)) == .orderedSame } }

    /// Keeps `b` as it is in `snapshot`. One with the same name is replaced.
    func add(_ b: Preset.Block, as name: String, snapshot: Int, firmware: Firmware) throws {
        var b = b
        b.states = Array(repeating: b.states[snapshot], count: b.states.count)
        b.snapshotBypass = false
        b.controllers = b.controllers.filter { if case .snapshots = $0.value { false } else { true } }      // `values` has the current ones
        let old = named(name)
        try change { $0.removeAll { $0.id == old?.id }; $0.append(Item(id: old?.id ?? UUID(), name: Self.clean(name), firmware: firmware, block: b)) }
    }
    func rename(_ id: UUID, to name: String) throws {
        if let n = named(name), n.id != id { throw Failure("There's already a favorite called “\(n.name)”.") }
        guard !Self.clean(name).isEmpty else { return }
        try change { all in if let i = all.firstIndex(where: { $0.id == id }) { all[i].name = Self.clean(name) } }
    }
    func remove(_ id: UUID) throws { try change { $0.removeAll { $0.id == id } } }

    /// Nothing changes here if it can't be written.
    private func change(_ work: (inout [Item]) -> Void) throws {
        guard !isDamaged else { throw Failure("The favorites file can't be read, so it's left as it is: \(file?.path ?? "").") }
        var new = items
        work(&new)
        if let file {
            let all = try new.map { i in
                var p = Preset(firmware: i.firmware)
                p[Self.place] = i.block
                return Saved(id: i.id, name: i.name, preset: try p.fileData())
            }
            try JSONEncoder().encode(all + unread).write(to: file, options: .atomic)
        }
        items = new
        sort()
    }
    private func sort() { items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
}

extension Editor {
    /// Why a favorite can't go in at `p`; nil if it can.
    func problem(_ f: Favorites.Item, at p: Place) -> String? {
        guard lib[f.block.model]?.firmwareName(stereo: f.block.stereo) != nil else { return "That block isn't in the \(preset.firmware.label)." }
        return preset.fitProblem(f.block, at: p, lib)
    }
    /// Its footswitches come along, but for those the preset uses for something else.
    func put(_ f: Favorites.Item, at p: Place) {
        if let why = problem(f, at: p) { return say(why) }
        var others = preset, b = f.block, left: Set<Int> = []
        others[p] = nil
        func isTaken(_ s: Int?) -> Bool {
            guard let s, others.usesSwitch(s) else { return false }
            left.insert(s)
            return true
        }
        if isTaken(b.footswitch) { b.footswitch = nil }
        b.controllers = b.controllers.filter { if case .range(let s, _, _, _) = $0.value { !isTaken(s.footswitch) } else { true } }
        edit("Add \(f.name)") { try $0.place(b, at: p, lib) }
        guard preset[p] == b else { return }
        selection = .place(p)
        if !left.isEmpty { say("\(left.sorted().map { "FS\($0)" }.joined(separator: " and ")) \(left.count == 1 ? "is" : "are") used already in this preset: “\(f.name)” came without \(left.count == 1 ? "it" : "them").") }
    }
}

/// Asks for a favorite's name, over the block in the chain.
struct FavoriteForm: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    let block: Preset.Block
    @State var name: String

    var body: some View {
        let old = app.favorites.named(name)
        VStack(alignment: .leading, spacing: 10) {
            Text("Add to Favorites").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
            Text(old == nil ? "Its knobs as they are in this snapshot, whether it's on, and its footswitch and pedals." : "There's one with this name: it will be replaced.")
                .font(.caption).foregroundStyle(old == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button(old == nil ? "Add" : "Replace", action: save).buttonStyle(.borderedProminent).disabled(Favorites.clean(name).isEmpty)
            }
        }
        .padding(14).frame(width: 290)
    }
    private func save() {
        guard !Favorites.clean(name).isEmpty else { return }
        dismiss()
        do {
            try app.favorites.add(block, as: name, snapshot: editor.preset.snapshot, firmware: editor.preset.firmware)
            editor.say("“\(Favorites.clean(name))” is in Favorites.")
        } catch { editor.say(error.localizedDescription) }
    }
}

/// A favorite in the models' list.
struct FavoriteRow: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    let item: Favorites.Item
    @State private var isRenaming = false
    @State private var isRemoving = false
    @State private var name = ""

    var body: some View {
        let m = editor.lib[item.block.model], place = editor.selectedPlace, why = place.flatMap { editor.problem(item, at: $0) }
        Button {
            if let place { editor.put(item, at: place) } else { editor.say("Pick a place in the chain first.") }
        } label: {
            HStack(spacing: 6) {
                if let m { ModelIcon(model: m, size: 26, symbolSize: 13) } else { Image(systemName: "questionmark").frame(width: 26, height: 26) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.name).lineLimit(1)
                    if let m, m.name != item.name { Text(m.name).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                if let m { Text(percent(m.load(stereo: item.block.stereo))).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 2).padding(.horizontal, 6).contentShape(.rect).opacity(why == nil ? 1 : 0.4)
        }
        .buttonStyle(.plain).help(why ?? "Right-click to rename or remove it")
        .draggable(Dragged.favorite(item.id).text) { Label(item.name, systemImage: "star.fill").padding(8) }
        .contextMenu {
            Button("Rename…") { name = item.name; isRenaming = true }
            Button("Remove from Favorites…", role: .destructive) { isRemoving = true }
        }
        .alert("Rename “\(item.name)”", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Rename") { attempt { try app.favorites.rename(item.id, to: name) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove “\(item.name)” from Favorites?", isPresented: $isRemoving) {
            Button("Remove", role: .destructive) { attempt { try app.favorites.remove(item.id) } }
        } message: { Text("Presets that use it stay as they are.") }
    }
    private func attempt(_ work: () throws -> Void) { do { try work() } catch { editor.say(error.localizedDescription) } }
}

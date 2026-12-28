import HXCore
import HXUSB
import SwiftUI
import UniformTypeIdentifiers

/// The unit's IR slots, with the cabinets' IRs and NAM A2 Lite's captures: adding files, renaming, exporting, deleting.
struct IRWindow: View {
    @Environment(IRLibrary.self) private var irs
    @Environment(UnitLibrary.self) private var unit
    @Environment(\.openWindow) private var openWindow
    static let id = "irs"
    enum Kind: String, CaseIterable { case nam = "NAM", ir = "IR", all = "All" }
    @State private var kind: Kind
    @State private var hidesEmpty = false
    @State private var picked: Set<Int> = []
    @State private var renaming: Int?
    @State private var name = ""
    @State private var isOver: Int?
    init(kind: Kind = .nam) { _kind = State(initialValue: kind) }

    private var slots: [Int] {
        IREntry.slots.filter { s in
            guard irs.entry(s) != nil else { return !hidesEmpty && (kind != .nam || SlotCapture.slots.contains(s)) }
            return kind == .all || irs.isNAM(s) == nil || irs.isNAM(s) == (kind == .nam)
        }
    }
    private var full: [Int] { picked.filter { irs.entry($0) != nil }.sorted() }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Picker("Show", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Toggle("Hide empty slots", isOn: $hidesEmpty)
                Spacer(minLength: 0)
                if unit.irEntries != nil {
                    let all = kind == .nam ? SlotCapture.slots : IREntry.slots
                    Text("\(free(all)) of \(all.count) slots free").foregroundStyle(.secondary)
                }
            }
            .padding(12)
            HStack(spacing: 24) {
                if kind != .ir { limit("NAM", .orange, "Captures: only slots \(SlotCapture.slots.lowerBound) to \(SlotCapture.slots.upperBound)") }
                if kind != .nam { limit("IR", .teal, "IRs: any slot, \(IREntry.slots.lowerBound) to \(IREntry.slots.upperBound)") }
                Spacer(minLength: 0)
            }
            .padding([.horizontal, .bottom], 12)
            Divider()
            if unit.irEntries == nil || !unit.isConnected {
                ContentUnavailableView(unit.isConnected ? "Not Read Yet" : "No HX Effects", systemImage: "cable.connector",
                                       description: Text(unit.isConnected ? "Read the unit's presets first (Unit > Read Presets)." : "Plug it in by USB and turn it on, with HX Edit closed."))
                    .frame(maxHeight: .infinity)
            } else { list }
            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 420)
        .task(id: unit.irEntries) { await irs.look() }
        .onChange(of: unit.isBusy) { if !unit.isBusy { Task { await irs.look() } } }
        .alert("Rename Slot \(renaming ?? 0)", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) {
            TextField("Name", text: $name)
            Button("Rename") { if let s = renaming { let n = name; Task { await irs.rename(s, to: n) } } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var list: some View {
        List(slots, id: \.self, selection: $picked) { s in
            row(s)
                .listRowBackground(isOver == s ? Color.accentColor.opacity(0.25) : nil)
                .dropDestination(for: URL.self) { urls, _ in add(urls, to: s); return true } isTargeted: { isOver = $0 ? s : isOver == s ? nil : isOver }
        }
        .contextMenu(forSelectionType: Int.self) { menu($0) } primaryAction: { if let s = $0.first { rename(s) } }
        .dropDestination(for: URL.self) { urls, _ in add(urls); return true }     // beside the slots
        .onDeleteCommand { delete(picked) }
        .disabled(irs.isBusy)
    }
    private func badge(_ kind: String, _ color: Color) -> some View {
        Text(kind).font(.caption2.weight(.semibold)).foregroundStyle(color).frame(width: 34).padding(.vertical, 2).background(color.opacity(0.15), in: .capsule)
    }
    private func limit(_ kind: String, _ color: Color, _ text: String) -> some View {
        HStack(spacing: 7) { badge(kind, color); Text(text).fontWeight(.medium) }
    }
    private func free(_ slots: ClosedRange<Int>) -> Int { slots.filter { irs.entry($0) == nil }.count }
    private func row(_ s: Int) -> some View {
        let e = irs.entry(s), nam = irs.isNAM(s), users = e == nil ? [] : irs.users[s] ?? []
        return HStack(spacing: 10) {
            Text("\(s)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
            badge(e == nil ? "" : nam == nil ? "…" : nam! ? "NAM" : "IR", nam == true ? .orange : .teal).opacity(e == nil ? 0 : 1)
            Text(verbatim: e?.name ?? "Empty").lineLimit(1).opacity(e == nil ? 0.4 : 1)
            if nam == true, !SlotCapture.slots.contains(s) {
                Label("NAM can't play it here", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    .help("Export it, and add it again to a slot from 1 to \(SlotCapture.slots.upperBound).")
            }
            Spacer(minLength: 8)
            if !users.isEmpty {
                Text(verbatim: users.count == 1 ? users[0] : "\(users.count) presets").font(.caption).foregroundStyle(.secondary).lineLimit(1).help(users.joined(separator: "\n"))
            }
        }
        .frame(maxWidth: .infinity).contentShape(.rect)
    }
    @ViewBuilder private func menu(_ s: Set<Int>) -> some View {
        let full = s.filter { irs.entry($0) != nil }
        if s.count == 1, let one = s.first { Button(full.isEmpty ? "Add a File Here…" : "Replace with a File…") { choose(for: one) } }
        if full.count == 1, let one = full.first {
            Button("Rename…") { rename(one) }
            Button("Export…") { export(one) }
        }
        if !full.isEmpty { Divider(); Button("Delete", role: .destructive) { delete(full) } }
    }
    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if irs.isBusy || !irs.status.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if irs.isBusy { ProgressView().controlSize(.small) } else {
                        Image(systemName: irs.isProblem ? "exclamationmark.triangle.fill" : "info.circle").foregroundStyle(irs.isProblem ? .orange : .secondary)
                    }
                    Text(verbatim: irs.status).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            HStack {
                Button("Add Files…", systemImage: "plus") { choose() }.disabled(!irs.canChange)
                Button("Get from TONE3000…", systemImage: "square.and.arrow.down") { openWindow(id: ToneWindow.id) }.help("Captures of real amps, to save on the unit")
                Spacer(minLength: 12)
                Group {
                    Button("Rename…") { rename(full[0]) }
                    Button("Export…") { export(full[0]) }
                }
                .disabled(!irs.canChange || full.count != 1)
                Button("Delete", role: .destructive) { delete(picked) }.disabled(!irs.canChange || full.isEmpty)
            }
            Text("Drop .nam or .wav files on a slot, or anywhere in the list. Captures have to be NAM A2 Lite.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: What the buttons do

    /// One file goes to the slot it's dropped on, several to empty ones.
    private func add(_ urls: [URL], to slot: Int? = nil) { Task { await irs.add(urls.filter(\.isFileURL), to: slot) } }
    private func choose(for slot: Int? = nil) {
        let p = NSOpenPanel()
        p.allowedContentTypes = SlotFile.types; p.allowsMultipleSelection = slot == nil
        p.message = slot.map { "A capture (.nam, A2 Lite) or an IR (.wav) for slot \($0)." } ?? "Captures (.nam, A2 Lite) and IRs (.wav). They go to empty slots."
        if p.runModal() == .OK { add(p.urls, to: slot) }
    }
    private func rename(_ s: Int) { if irs.canChange, let e = irs.entry(s) { name = e.name; renaming = s } }
    private func delete(_ s: Set<Int>) { Task { await irs.delete(s) } }
    private func export(_ s: Int) {
        guard let e = irs.entry(s) else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.wav]; p.nameFieldStringValue = e.name.replacing("/", with: "-") + ".wav"
        if p.runModal() == .OK, let u = p.url { Task { await irs.export(s, to: u) } }
    }
}

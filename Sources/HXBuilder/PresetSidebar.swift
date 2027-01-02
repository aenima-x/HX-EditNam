import HXCore
import HXUSB
import SwiftUI

/// Beside a preset's name: what was changed in it isn't stored yet.
struct UnsavedMark: View {
    var body: some View {
        Circle().fill(.orange).frame(width: 8, height: 8).help("Changed, and not saved yet")
            .accessibilityElement().accessibilityLabel("Not saved")
    }
}

private struct PlayingMark: View {
    @Environment(\.backgroundProminence) private var background
    var body: some View {
        // on the selected row, which is as blue as the mark, it's white
        Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(background == .increased ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
            .help("Loaded on the unit")
    }
}

/// A preset dragged in the list, onto another slot.
struct DraggedPreset {
    let row: Int
    var text: String { "hx-preset:\(row)" }
    init(row: Int) { self.row = row }
    init?(_ s: String) {
        guard s.hasPrefix("hx-preset:"), let n = Int(s.dropFirst(10)), (0..<128).contains(n) else { return nil }
        row = n
    }
}

/// A row of the list that can be dragged, and dropped on.
private struct Movable: ViewModifier {
    @Environment(AppController.self) private var app
    let preset: UnitLibrary.Stored, isFromUnit: Bool
    @State private var isTarget = false

    func body(content: Content) -> some View {
        Group {
            if isFromUnit, !preset.isBlank {
                content.draggable(DraggedPreset(row: preset.id).text) {
                    Text("\(preset.entry.slot)  \(preset.entry.name)").padding(.horizontal, 10).padding(.vertical, 5).background(.tint.opacity(0.35), in: .capsule)
                }
            } else { content }
        }
        .dropDestination(for: String.self) { items, _ in
            guard let d = items.first.flatMap(DraggedPreset.init), app.canMove(row: d.row, to: preset.id) else { return false }
            // after the drag is over: it asks first
            DispatchQueue.main.async { app.move(row: d.row, to: preset.id) }
            return true
        } isTargeted: { isTarget = $0 && isFromUnit }
        .overlay { if isTarget { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2).padding(.horizontal, -5) } }
    }
}

struct PresetSidebar: View {
    @Environment(AppController.self) private var app
    @Environment(UnitLibrary.self) private var unit
    @Environment(Editor.self) private var editor
    @Environment(\.openWindow) private var openWindow
    @State private var search = ""

    static func slot(_ i: Int) -> String { PresetEntry.slot(i) }

    var body: some View {
        List(selection: Binding { app.openRow } set: { if let r = $0 { app.open(row: r) } }) {
            Section(title) {
                ForEach(unit.presets.filter { search.isEmpty || $0.entry.name.localizedCaseInsensitiveContains(search) || $0.entry.slot.lowercased().hasPrefix(search.lowercased()) }) { p in
                    HStack(spacing: 5) {
                        Text(p.entry.slot).font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 28, alignment: .leading)
                        // before the name, with its room always kept: a long name can't push it out
                        UnsavedMark().opacity(app.isUnsaved(row: p.id) ? 1 : 0).accessibilityHidden(!app.isUnsaved(row: p.id))
                        Text(p.bytes == nil ? "Empty" : p.entry.name).lineLimit(1)
                        Spacer(minLength: 0)
                        if unit.loaded == p.id { PlayingMark() }
                    }
                    .opacity(p.isBlank ? 0.45 : 1)
                    .frame(height: 24).contentShape(.rect)      // the whole row, so that a drop between two isn't lost
                    .contextMenu {
                        Button("Copy “\(p.entry.name)”") { app.copy(row: p.id) }.disabled(p.bytes == nil || unit.source != .unit)
                        Button(app.copied.map { "Paste “\($0.name)” in \(p.entry.slot)" } ?? "Paste") { Task { await app.paste(row: p.id) } }
                            .disabled(!app.canPaste || app.copied?.bytes == p.bytes)
                        Divider()
                        Button("New Preset Here") { app.newPreset(in: p.id) }.disabled(!app.canSend || !p.isBlank)
                        Button("Clear \(p.entry.slot)…", role: .destructive) { Task { await app.clear(row: p.id) } }.disabled(!app.canSend || p.isBlank)
                    }
                    .modifier(Movable(preset: p, isFromUnit: unit.source == .unit))
                    .listRowInsets(.init(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .selectionDisabled(p.bytes == nil)
                    .tag(p.id)
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search presets")
        .overlay { if unit.presets.isEmpty { placeholder } }
        .safeAreaInset(edge: .bottom) { footer }
    }
    private static func other(_ name: String) -> String { "The \(name) is plugged in. This app only works with the HX Effects, and sends nothing to it." }
    private var title: String {
        switch unit.source {
        case .none: ""
        case .unit: "On the HX Effects"
        case .file(let n): n
        }
    }
    @ViewBuilder private var placeholder: some View {
        if !unit.isReading {
            ContentUnavailableView {
                Label(unit.isConnected ? "No Presets Read" : unit.otherModel == nil ? "No HX Effects" : "Not an HX Effects", systemImage: "cable.connector")
            } description: {
                Text(unit.isConnected ? "Quit HX Edit, then read the unit." : unit.otherModel.map(Self.other) ?? "Plug it in by USB and turn it on, with HX Edit closed.")
            } actions: { Button("Open Backup…") { app.openBackup() } }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            switch unit.state {
            case .reading(let f): ProgressView(value: f) { Text("Reading the presets…").font(.caption) }
            case .sending: ProgressView { Text("Sending…").font(.caption) }.controlSize(.small)
            case .failed(let why): Text(why).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            case .idle: EmptyView()
            }
            HStack {
                Button("Read Unit", systemImage: "arrow.clockwise") { Task { await app.readUnit() } }
                Button("Back Up…") { Task { await app.backUp() } }
            }
            .controlSize(.small).disabled(!unit.isConnected || unit.isBusy)
            Button("IRs and NAM Captures…", systemImage: "waveform") { openWindow(id: IRWindow.id) }.controlSize(.small)
                .help("Put your own .nam captures and .wav IRs on the unit, rename them or delete them")
            if let n = unit.otherModel, !unit.presets.isEmpty { Text(Self.other(n)).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if unit.isConnected, app.unitFirmware == nil {
                Button("Choose Its Firmware…", systemImage: "exclamationmark.triangle.fill") { app.showsFirmware = true }.controlSize(.small).tint(.orange)
                    .help("Presets can be sent once it's known which firmware the unit runs")
            } else {
                Picker("Unit runs", selection: Binding { editor.firmware } set: { app.unitRuns($0) }) {
                    ForEach(Firmware.allCases, id: \.self) { Text($0.label.replacingOccurrences(of: " firmware", with: "")).tag($0) }
                }
                .controlSize(.small)
                .help("The firmware on your HX Effects. The unit can't tell, and a preset made for another one can lock it up.")
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 10).background(.bar)
    }
}

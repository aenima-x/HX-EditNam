import HXCore
import SwiftUI

struct MainView: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    @Environment(\.undoManager) private var undoManager
    @AppStorage("showModels") private var showModels = true
    /// What the models' list starts with.
    var showsFavorites = false

    var body: some View {
        NavigationSplitView {
            PresetSidebar().navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            ScrollView {
                VStack(spacing: 12) {
                    if let v = app.updates.available { UpdateNotice(updates: app.updates, version: v) }
                    if app.live.isOn || app.live.problem != nil { LiveBar() }
                    if !editor.notKept.isEmpty { NotKeptNotice(items: editor.notKept, isStored: editor.preset.base != nil) }
                    SnapshotBar()
                    switch app.tab {
                    case .blocks:
                        ChainView().panel()
                        SelectionEditor()
                    case .switches: SwitchesView()
                    case .commands: CommandCenterView()
                    }
                }
                .padding(14)
            }
            .frame(minWidth: 740)
            .overlay(alignment: .bottom) { MessageView() }
            .inspector(isPresented: $showModels) { ModelBrowser(showsFavorites: showsFavorites).inspectorColumnWidth(min: 230, ideal: 260, max: 340) }
        }
        .navigationTitle(editor.preset.name.isEmpty ? "New Preset" : editor.preset.name)
        .navigationSubtitle(subtitle)
        .toolbar {
            if let logo = Artwork.shared.logo {
                // not a button: without the glass that macOS 26 puts behind one
                if #available(macOS 26, *) {
                    ToolbarItem { LogoView(line6: logo, unit: Artwork.shared.unitLogo) }.sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem { LogoView(line6: logo, unit: Artwork.shared.unitLogo) }
                }
            }
            ToolbarItem {
                Toggle(isOn: Binding { app.live.isOn } set: { _ in Task { await app.toggleLive() } }) { Label { Text("Live") } icon: { LiveBolt(live: app.live) } }
                    .help(!app.live.isOn ? "Live editing is off: the unit doesn't hear your changes. Click to turn it on."
                        : app.live.isLive ? "Live: the unit plays your changes as you make them. Click to turn it off."
                        : "Live editing is on, but the unit doesn't have everything yet: see the bar below. Click to turn it off.").disabled(!app.canGoLive)
            }
            ToolbarItem {
                Button("Send to Unit", systemImage: "arrow.up.to.line") { app.askWhereToSend() }
                    .help("Store the preset in a slot of the HX Effects").disabled(!app.canSend)
            }
            ToolbarItem {
                Button("Models", systemImage: "sidebar.trailing") { showModels.toggle() }.help("Show or hide the models")
            }
        }
        .onChange(of: undoManager, initial: true) { editor.undoManager = undoManager }
        .onChange(of: editor.preset) { app.saveDraft() }
        .background(NoInitialFocus())
        .sheet(isPresented: Bindable(app).showsSending) { SendView() }
        .sheet(isPresented: Bindable(app).showsSettings) { SettingsView() }
        .sheet(isPresented: Bindable(app).showsFirmware) { FirmwareView() }
    }
    private var subtitle: String {
        let from = app.openRow.map { row in
            if case .file(let n) = app.unit.source { "\(PresetSidebar.slot(row)), from \(n)" } else { "\(PresetSidebar.slot(row)), from the unit" }
        } ?? app.file?.lastPathComponent
        return [from, editor.hasChanges ? "Edited" : nil].compactMap { $0 }.joined(separator: " — ")
    }
}

private struct LogoView: View {
    let line6: NSImage, unit: NSImage?
    var body: some View {
        HStack(spacing: 12) {
            // only its shape: it's light grey, which a light window would hide
            if let unit { Image(nsImage: unit).renderingMode(.template).resizable().interpolation(.high).scaledToFit().frame(width: 110).foregroundStyle(.primary).accessibilityLabel("HX Effects") }
            Image(nsImage: line6).resizable().interpolation(.high).scaledToFit().frame(width: 110).accessibilityLabel("Line 6")
        }
        .padding(.horizontal, 6)
    }
}

/// Or the preset's name starts out selected, one key from being lost.
private struct NoInitialFocus: NSViewRepresentable {
    final class Watcher: NSView {
        override func viewDidMoveToWindow() {
            DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(nil) }
        }
    }
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_: Watcher, context: Context) {}
}

/// Green: the unit plays what's here. Orange: not all of it. Struck out: off.
private struct LiveBolt: View {
    let live: LiveEditing
    var body: some View {
        Image(systemName: live.isOn ? "bolt.fill" : "bolt.slash.fill").symbolRenderingMode(.palette)
            .foregroundStyle(!live.isOn ? AnyShapeStyle(.secondary) : AnyShapeStyle(live.isLive ? Color.green : .orange))
    }
}

struct LiveBar: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    @Environment(UnitLibrary.self) private var unit

    var body: some View {
        let live = app.live, slot = live.slot.map(PresetSidebar.slot) ?? "?", idle = live.state == .on && !unit.isBusy && !live.isPaused
        HStack(spacing: 10) {
            LiveBolt(live: live)
            VStack(alignment: .leading, spacing: 2) {
                if live.isOn { Text(status(slot)).fixedSize(horizontal: false, vertical: true) }
                if let p = live.problem { Text(p).foregroundStyle(live.isOn ? .secondary : .primary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            if live.problem != nil { Button("Dismiss", systemImage: "xmark") { live.clearProblem() }.labelStyle(.iconOnly).buttonStyle(.plain) }
            if !live.isOn, app.canGoLive { Button("Go Live") { Task { await app.toggleLive() } } }
            if live.isOn {
                if live.isLive || live.isPaused { Button("Save in \(slot)") { Task { await app.saveLive() } }.disabled(!idle || !editor.hasChanges) } else {
                    Button("Discard and Open \(slot)") { live.readAgain() }.disabled(!idle).help("Drop what's here, and open what the unit plays")
                    if let home = live.home.map(PresetSidebar.slot) {
                        Button("Back to \(home)") { live.goHome() }.help("Have the unit play \(home) again, with what you changed").buttonStyle(.borderedProminent).disabled(!idle)
                    } else if live.isApart {
                        Button("Apply to \(slot)") { Task { await app.apply() } }.help("Store what's here in \(slot), and play it").buttonStyle(.borderedProminent).disabled(!idle)
                    }
                }
            }
        }
        .font(.callout).panel()
        .overlay { if live.isOn, live.isApart { RoundedRectangle(cornerRadius: 12).strokeBorder(.orange, lineWidth: 2) } }
    }
    private func status(_ slot: String) -> String {
        let live = app.live
        if live.state == .starting { return "Reading what the unit plays…" }
        if unit.isBusy || live.isPaused { return "Live editing goes on in a moment." }
        if live.isRearranged { return "\(slot) has blocks on both paths at the same place. Here they're moved along, and the unit gets it like this with your first change." }
        if live.isApart { return "Not live: what you change here doesn't reach the unit. It's playing \(slot), and this is \(live.home.map { "\(PresetSidebar.slot($0)), with changes that aren't saved" } ?? "something else")." }
        if let w = live.waiting { return "The unit doesn't have your last change. \(w)" }
        return "Live on \(slot): the unit plays your changes as you make them. Save keeps them."
    }
}

private struct NotKeptNotice: View {
    /// `isStored`: it came from the unit, and goes back whole if nothing is changed.
    let items: [String], isStored: Bool
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("The editor can't show everything in this preset").fontWeight(.semibold)
                Text(items.joined(separator: "; ") + (isStored ? ". Sent back unchanged, the preset keeps it; change anything and it's left out." : ". It was left out.")).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.callout).frame(maxWidth: .infinity, alignment: .leading).panel()
    }
}

private struct MessageView: View {
    @Environment(Editor.self) private var editor
    var body: some View {
        if let m = editor.message {
            Text(m.text).padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial, in: .capsule)
                .shadow(radius: 6, y: 2).padding(18).transition(.opacity)
                .task(id: m.id) {
                    AccessibilityNotification.Announcement(m.text).post()
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { editor.clearMessage(m) }
                }
        }
    }
}

private struct SnapshotBar: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor

    var body: some View {
        let p = editor.preset
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                LimitedField(title: "Preset name", text: p.name, limit: Preset.nameLimit, bytes: true) { n in editor.edit("Rename Preset") { $0.name = n } }
                    .font(.headline).frame(maxWidth: 220)
                UnsavedMark().opacity(editor.hasChanges ? 1 : 0).accessibilityHidden(!editor.hasChanges)
                Spacer(minLength: 0)
                let commands = p.commands.filter { $0.type != 0 }.count
                Picker("Show", selection: Bindable(app).tab) {
                    Text("Blocks").tag(AppController.Tab.blocks)
                    Text("Footswitches").tag(AppController.Tab.switches)
                    Text(commands > 0 ? "Commands (\(commands))" : "Commands").tag(AppController.Tab.commands)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().help("The chain, what the footswitches do, or Command Center")
                Spacer(minLength: 0)
                dsp
            }
            HStack(spacing: 14) {
                Picker("Snapshot", selection: Binding { p.snapshot } set: { editor.selectSnapshot($0) }) {
                    ForEach(p.snapshotNames.indices, id: \.self) { Text(p.snapshotNames[$0]).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                LimitedField(title: "Snapshot name", text: p.snapshotNames[p.snapshot], limit: Preset.snapshotNameLimit) { n in
                    editor.edit("Rename Snapshot") { $0.snapshotNames[$0.snapshot] = n }
                }
                .frame(width: 110).help("The name of the snapshot picked")
                Spacer(minLength: 0)
            }
        }
        .panel()
    }
    private var dsp: some View {
        let load = editor.preset.load(editor.lib), amps = editor.preset.blocks.filter { editor.lib[$0.model]?.isAmp ?? false }.count
        let color: Color = load.total > 100 ? .red : load.total > 85 ? .orange : .green
        return HStack(spacing: 8) {
            Text("DSP").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ProgressView(value: min(100, load.total), total: 100).tint(color).frame(width: 90)
            Text(percent(load.total) + (amps > 0 ? " · \(amps)/\(Preset.ampLimit) amps" : "")).font(.callout.monospacedDigit()).fixedSize()
        }
        .help(load.copying > 0 ? "\(percent(load.copying)) of it is \(load.overlays) overlay effects being copied in" : "How much of the unit's DSP the preset takes")
        .accessibilityElement(children: .combine)
    }
}

/// A text field that keeps to the unit's limit. The change counts once, when it's done.
struct LimitedField: View {
    let title: String, text: String, limit: Int
    var bytes = false, canBeEmpty = false
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft).textFieldStyle(.roundedBorder).focused($focused).help(title)
            .onChange(of: text, initial: true) { draft = text }
            .onChange(of: draft) {
                while (bytes ? draft.utf8.count : draft.count) > limit { draft.removeLast() }
            }
            .onChange(of: focused) { if !focused { done() } }
            .onSubmit(done)
    }
    private func done() {
        if draft.isEmpty, !canBeEmpty { draft = text } else if draft != text { commit(draft) }
    }
}

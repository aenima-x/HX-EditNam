import HXCore
import HXUSB
import SwiftUI

/// Where the preset goes on the unit, what that replaces, and what stands in the way.
struct SendView: View {
    @Environment(AppController.self) private var app
    @Environment(Editor.self) private var editor
    @Environment(UnitLibrary.self) private var unit
    @Environment(\.dismiss) private var dismiss
    @AppStorage("playAfterSending") private var plays = true
    @State private var slot: Int?
    @State private var problem: String?

    private var target: UnitLibrary.Stored? { unit.presets.first { $0.id == slot } }

    var body: some View {
        let unchanged = editor.preset.isAsRead(editor.lib), blocked = app.firmwareProblem ?? (unchanged ? nil : editor.preset.problems(editor.lib).first)
        VStack(alignment: .leading, spacing: 14) {
            Text("Send “\(editor.preset.name)” to the HX Effects").font(.headline)
            Picker("Slot", selection: $slot) {
                ForEach(unit.presets) { p in Text("\(p.entry.slot)  \(p.bytes == nil ? "Empty" : p.entry.name)").tag(Int?.some(p.id)) }
            }
            Toggle("Play it on the unit afterwards", isOn: $plays)
            VStack(alignment: .leading, spacing: 8) {
                if let blocked { note(blocked, "xmark.octagon.fill", .red) }
                if let t = target, t.bytes != nil { note("Replaces “\(t.entry.name)” in \(t.entry.slot). A copy of it is kept first.", "arrow.triangle.2.circlepath", .orange) }
                if !editor.notKept.isEmpty, !unchanged { note("Left out: \(editor.notKept.joined(separator: "; ")).", "exclamationmark.triangle.fill", .orange) }
                if blocked == nil { note("Made for the \(editor.firmware.label), which you said this unit runs. If it runs another one, the preset can lock it up.", "cpu", .secondary) }
                if let problem { note(problem, "xmark.octagon.fill", .red) }
            }
            .font(.callout)
            HStack {
                if unit.isBusy {
                    ProgressView().controlSize(.small)
                    Text("Don't unplug the unit.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(unit.isBusy)
                Button(target?.bytes == nil ? "Send" : "Replace \(target!.entry.slot)") { send() }
                    .keyboardShortcut(.defaultAction).disabled(target == nil || blocked != nil || !app.canSend)
            }
        }
        .padding(20).frame(width: 460)
        .onAppear { if slot == nil { slot = app.suggestedSlot } }
        .onChange(of: slot) { problem = nil }
        .interactiveDismissDisabled(unit.isBusy)
    }
    private func note(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }
    private func send() {
        guard let slot else { return }
        problem = nil
        Task {
            do { try await app.send(to: slot, loads: plays); dismiss() } catch { problem = error.localizedDescription }
        }
    }
}

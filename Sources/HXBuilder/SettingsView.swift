import HXUSB
import SwiftUI

/// The unit's own settings, which HX Edit has no page for. They are read when this opens, and each change goes at once.
struct SettingsView: View {
    @Environment(UnitLibrary.self) private var unit
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Global Settings").font(.headline)
            Text("Of the HX Effects itself, for every preset. The same as Global Settings > Ins/Outs on the unit.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                ForEach(GlobalSetting.allCases, id: \.self) { s in
                    GridRow {
                        Text(s.label)
                        Picker(s.label, selection: Binding { unit.levels?[s] } set: { if let line = $0, line != unit.levels?[s] { change(s, line) } }) {
                            Text("Instrument").tag(Bool?.some(false))
                            Text("Line").tag(Bool?.some(true))
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                    }
                }
            }
            .disabled(unit.levels == nil || unit.isBusy)
            Label("Turn your amp down before changing a level: it can get much louder.", systemImage: "speaker.wave.3.fill")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem { Label(problem, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if unit.isBusy { ProgressView().controlSize(.small) }
                if problem != nil, !unit.isBusy { Button("Read Again") { Task { await read() } } }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(unit.isBusy)
            }
        }
        .padding(20).frame(width: 400)
        .task { await read() }
        .interactiveDismissDisabled(unit.isBusy)
    }
    private func read() async {
        problem = nil
        do { try await unit.readLevels() } catch { problem = error.localizedDescription }
    }
    private func change(_ s: GlobalSetting, _ line: Bool) {
        problem = nil
        Task { do { try await unit.set(s, line: line) } catch { problem = error.localizedDescription } }
    }
}

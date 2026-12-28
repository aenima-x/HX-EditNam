import HXCore
import SwiftUI

/// Asks which firmware this HX Effects runs: the unit can't tell, and a preset made for another one can lock it up.
/// Nothing is sent to a unit until that is known.
struct FirmwareView: View {
    @Environment(AppController.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var choice: Firmware?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Which firmware does this HX Effects run?").font(.headline)
            Text("The unit can't tell, and a preset made for another firmware can lock it up. Presets can be sent once you choose. It's asked once for each unit.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Firmware", selection: $choice) {
                ForEach(Firmware.allCases, id: \.self) { f in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.label)
                        Text(f == .stock ? "Line 6's own. If you never installed another, it's this one." : "From hx-effects-nam-lite's setup page.").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2).tag(Firmware?.some(f))
                }
            }
            .pickerStyle(.radioGroup).labelsHidden()
            Text("Not sure? Choose Not Now: you can still read, edit and save presets on the Mac.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Not Now", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Choose") { if let choice { app.unitRuns(choice) }; dismiss() }.keyboardShortcut(.defaultAction).disabled(choice == nil)
            }
        }
        .padding(20).frame(width: 420)
    }
}

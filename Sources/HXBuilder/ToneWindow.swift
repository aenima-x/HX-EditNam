import HXCore
import HXUSB
import SwiftUI

/// TONE3000's captures, heard on the unit while playing.
struct ToneWindow: View {
    @Environment(ToneLibrary.self) private var tones
    static let id = "tone3000"
    /// The window's only size: everything fits, but for long lists, which scroll.
    static let size = CGSize(width: 1000, height: 720)

    var body: some View {
        Group {
            if tones.isSignedIn {
                HStack(spacing: 0) {
                    ToneList().frame(width: 340)
                    Divider()
                    ToneDetail().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else { Welcome() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text("Powered by").foregroundStyle(.secondary)
                Link(destination: URL(string: "https://www.tone3000.com")!) { ToneLogo(width: 92) { Text("TONE3000") } }
                Spacer()
                if let n = tones.user?.username { Text("@\(n)").foregroundStyle(.secondary) }
                if tones.isSignedIn { Button("Sign Out") { tones.signOut() }.buttonStyle(.link) }
            }
            .font(.caption).padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .task { await tones.start() }
    }
}

/// TONE3000's logo, or its name when the app was built without pictures.
private struct ToneLogo<Name: View>: View {
    let width: CGFloat
    @ViewBuilder let name: Name
    var body: some View {
        if let i = Artwork.shared.toneLogo { Image(nsImage: i).resizable().scaledToFit().frame(width: width).accessibilityLabel("TONE3000") } else { name }
    }
}

private struct Welcome: View {
    @Environment(ToneLibrary.self) private var tones
    @State private var key = ""

    var body: some View {
        VStack(spacing: 16) {
            ToneLogo(width: 360) { Text("TONE3000").font(.largeTitle.weight(.bold)) }.padding(.bottom, 6)
            Text("Neural Amp Modeler captures of real amps and pedals, made by musicians everywhere. Sign in, pick a tone, and hear its captures on your HX Effects while you play.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            if tones.key.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This app needs a TONE3000 key of your own").font(.headline)
                    Text("Make a publishable key in your TONE3000 settings. If it asks for a redirect address, use \(ToneService.redirect).").foregroundStyle(.secondary)
                    HStack {
                        TextField("t3k_pub_…", text: $key).textFieldStyle(.roundedBorder).font(.body.monospaced()).onSubmit(save)
                        Button("Use Key", action: save).disabled(key.isEmpty)
                    }
                    Link("Open TONE3000", destination: URL(string: "https://www.tone3000.com")!)
                }
                .panel()
            } else {
                Button("Continue") { Task { await tones.browse() } }.buttonStyle(.borderedProminent).controlSize(.large)
                Button("Change Key…") { key = ""; tones.setKey("") }.buttonStyle(.link)
            }
            if !tones.status.isEmpty { StatusLine() }
        }
        .frame(maxWidth: 460).frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
    /// A wrong one isn't left on screen: it may be the secret one.
    private func save() { tones.setKey(key); key = "" }
}

private struct StatusLine: View {
    @Environment(ToneLibrary.self) private var tones
    var body: some View {
        Label { Text(tones.status).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: tones.isProblem ? "exclamationmark.triangle.fill" : "info.circle").foregroundStyle(tones.isProblem ? .orange : .secondary)
        }
        .font(.callout)
    }
}

private struct ToneList: View {
    @Environment(ToneLibrary.self) private var tones

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: Binding { tones.tab } set: { t in Task { await tones.show(t) } }) { ForEach(ToneLibrary.Tab.allCases) { Text($0.name).tag($0) } }
                    .labelsHidden().fixedSize()
                Spacer()
                Button("Browse TONE3000") { Task { await tones.browse() } }
            }
            .padding(12)
            List(selection: Binding { tones.tone?.id } set: { id in if let id { Task { await tones.open(id) } } }) {
                ForEach(tones.tones ?? []) { t in
                    HStack(spacing: 10) {
                        Cover(tone: t, size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).fontWeight(.medium).lineLimit(2)
                            Text("\(t.gearName) · NAM · \(t.creator)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.vertical, 3).tag(t.id)
                }
            }
            .overlay {
                if tones.tones == nil { ProgressView() } else if tones.tones!.isEmpty {
                    ContentUnavailableView("No NAM Tones Here", systemImage: "waveform", description: Text("Favorite some on TONE3000, or browse it."))
                }
            }
        }
    }
}

private struct Cover: View {
    let tone: Tone, size: CGFloat
    var body: some View {
        AsyncImage(url: tone.picture) { $0.resizable().scaledToFill() } placeholder: {
            ZStack { Rectangle().fill(.quaternary); Image(systemName: "waveform").foregroundStyle(.secondary) }
        }
        .frame(width: size, height: size).clipShape(.rect(cornerRadius: size / 7)).accessibilityHidden(true)
    }
}

private struct ToneDetail: View {
    @Environment(ToneLibrary.self) private var tones
    @Environment(UnitLibrary.self) private var unit

    var body: some View {
        if let t = tones.tone {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        Cover(tone: t, size: 96)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                            Text("\(t.gearName) · NAM · by \(t.creator)").foregroundStyle(.secondary)
                            Text("License: \(t.license ?? "not given")").font(.caption).foregroundStyle(.secondary)
                            if let u = t.page { Link("Open on TONE3000", destination: u).font(.caption) }
                        }
                    }
                    if let d = t.description, !d.isEmpty { Text(verbatim: d).font(.callout).lineLimit(6).textSelection(.enabled) }
                    listening.panel()
                    if tones.captures == nil { ProgressView().frame(maxWidth: .infinity) } else if tones.captures!.isEmpty {
                        Text("This tone has no A2 captures, the ones the HX Effects plays.").foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 0) { ForEach(tones.captures!) { row($0) } }
                    }
                }
                .padding(16)
            }
        } else {
            ContentUnavailableView("Pick a Tone", systemImage: "waveform", description: Text("Yours are on the left. Browse TONE3000 has them all."))
        }
    }
    private func row(_ c: ToneCapture) -> some View {
        VStack(spacing: 0) {
            HStack {
                if tones.heard?.capture == c { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint) }
                VStack(alignment: .leading) {
                    Text(verbatim: c.name)
                    if let why = tones.unplayable[c.id] { Text(why).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Audition") { Task { await tones.audition(c) } }.disabled(!tones.canSend || tones.unplayable[c.id] != nil)
            }
            .padding(.vertical, 8)
            Divider()
        }
    }
    @ViewBuilder private var listening: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                SlotPicker(title: "Listen in slot", slot: Bindable(tones).slot)
                Text("Set NAM A2 Lite's Model to \(tones.slot).").font(.caption).foregroundStyle(.secondary)
            }
            if !unit.isConnected { Text("Plug in the HX Effects, with HX Edit closed, to hear captures.").font(.callout).foregroundStyle(.secondary) }
            else if unit.irEntries == nil { Text("Read the unit's presets first (Unit > Read Presets).").font(.callout).foregroundStyle(.secondary) }
            if tones.isBusy || !tones.status.isEmpty {
                HStack { if tones.isBusy { ProgressView().controlSize(.small) }; StatusLine() }
            }
            if let h = tones.heard { Divider(); Keeper(heard: h).id(h.capture.id) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SlotPicker: View {
    @Environment(UnitLibrary.self) private var unit
    let title: String
    @Binding var slot: Int
    var body: some View {
        Picker(title, selection: $slot) {
            ForEach(SlotCapture.slots, id: \.self) { n in Text(verbatim: "\(n)  \(unit.irs == nil ? "" : unit.irs![n] ?? "(empty)")").tag(n) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)           // a long name is cut, not what is beside it
    }
}

/// Keeps the capture being heard in a slot of its own.
private struct Keeper: View {
    @Environment(ToneLibrary.self) private var tones
    @Environment(UnitLibrary.self) private var unit
    let heard: ToneLibrary.Heard
    @State private var slot = 0
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            (Text("Hearing ") + Text(verbatim: heard.capture.name).bold() + Text(verbatim: " from \(heard.tone.title) by \(heard.tone.creator)")).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("Name on the unit") { TextField("Name on the unit", text: $name).labelsHidden().textFieldStyle(.roundedBorder) }
            // what the knob has room for
            Text(verbatim: "NAM's Model knob shows “\(name.prefix(9))”.").font(.caption).foregroundStyle(.secondary)
            HStack {
                SlotPicker(title: "Keep in", slot: $slot)
                Button("Keep") { Task { await tones.keep(in: slot, as: name) } }.disabled(!tones.canSend || slot == heard.slot || name.trimmingCharacters(in: .whitespaces).isEmpty).fixedSize()
            }
        }
        .onAppear {
            name = heard.capture.name
            slot = SlotCapture.slots.first { unit.irs?[$0] == nil && $0 != heard.slot } ?? (heard.slot == 1 ? 2 : 1)
        }
    }
}

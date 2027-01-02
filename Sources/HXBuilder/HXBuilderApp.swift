import HXCore
import SwiftUI

@main struct HXBuilderApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("HX-Effects Editor", id: "main") {
            if let app = delegate.app { MainView().environment(app).environment(app.editor).environment(app.unit) } else {
                ContentUnavailableView("The app's model data is missing", systemImage: "exclamationmark.triangle", description: Text("Install the app again."))
            }
        }
        .defaultSize(width: 1320, height: 860)
        .commands { if let app = delegate.app { MenuCommands(app: app, editor: app.editor, unit: app.unit) } }
        Window("TONE3000", id: ToneWindow.id) {
            if let app = delegate.app { WhenShown { ToneWindow().environment(app.tones).environment(app.unit) } }
        }
        .windowResizability(.contentSize).defaultLaunchBehavior(.suppressed)
        Window("IRs and NAM Captures", id: IRWindow.id) {
            if let app = delegate.app { IRWindow().environment(app.irs).environment(app.unit) }
        }
        .defaultSize(width: 760, height: 680).defaultLaunchBehavior(.suppressed)
    }
}

/// SwiftUI makes the content of every window as the app starts, even of those that stay closed. This waits until it is shown:
/// `tones` asks for the sign-in in the Keychain, where macOS may ask the person first, and nothing would show until they answer.
private struct WhenShown<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let app = try? AppController.standard()

    /// Always dark, whatever the Mac is set to: before the first window shows.
    func applicationWillFinishLaunching(_: Notification) { NSApp.appearance = NSAppearance(named: .darkAqua) }
    func applicationDidFinishLaunching(_: Notification) {
        NSApp.setActivationPolicy(.regular)                     // when run without its bundle
        NSWindow.allowsAutomaticWindowTabbing = false
        guard let app else { return }
        Task { await app.unit.watch() }
        Task { await app.updates.checkIfDue() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
    func application(_: NSApplication, open urls: [URL]) { if let u = urls.first { app?.open(file: u) } }

    /// Waits for a reading to end properly, or a preset to arrive: quitting halfway can leave the unit's USB stuck, or a
    /// slot damaged.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app else { return .terminateNow }
        app.saveDraft(now: true)
        guard app.unit.isBusy || app.live.isOn else { return .terminateNow }
        Task {
            await app.unit.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct MenuCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let app: AppController, editor: Editor, unit: UnitLibrary

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About HX-Effects Editor") { showAbout() }
            Divider()
            Button("Check for Updates…") { Task { await checkForUpdates() } }.disabled(app.updates.isChecking)
            Toggle("Check for Updates Automatically", isOn: Bindable(app.updates).isAutomatic)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Preset") { app.new() }.keyboardShortcut("n")
            Button("Open…") { app.openFile() }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button(app.saveTitle) { Task { await app.save() } }.keyboardShortcut("s")
            Button("Save a File on the Mac…") { app.saveToFile() }.keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("Export for HX Edit…") { app.exportHelix() }.disabled(editor.preset.blocks.isEmpty)
        }
        CommandMenu("Block") {
            let place = editor.selectedPlace, has = editor.selectedBlock != nil
            Button("Turn On or Off") { place.map(editor.toggle) }.keyboardShortcut("b").disabled(!has)
            Button("Move Left") { shift(-1) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(!has || place?.slot == 0)
            Button("Move Right") { shift(1) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(!has || place?.slot == Preset.slots - 1)
            Button("Move to the Other Path") { place.map { editor.move($0, to: .init(path: 1 - $0.path, slot: $0.slot)) } }
                .keyboardShortcut(place?.path == 1 ? .upArrow : .downArrow, modifiers: [.command, .option]).disabled(!has)
            Divider()
            Button("Copy Block") { place.map(editor.copy) }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(!has)
            Button("Paste Block") { place.map { editor.paste(at: $0) } }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(place == nil || editor.copied == nil)
            Divider()
            Button("Reset Block") { place.map(editor.reset) }.disabled(!has)
            Button("Remove Block") {
                // while typing, it is the text's own shortcut
                if let text = NSApp.keyWindow?.firstResponder as? NSTextView { text.deleteToBeginningOfLine(nil) } else { place.map(editor.remove) }
            }.keyboardShortcut(.delete).disabled(!has)
        }
        CommandMenu("Snapshot") {
            ForEach(editor.preset.snapshotNames.indices, id: \.self) { i in
                Toggle(editor.preset.snapshotNames[i], isOn: Binding { editor.preset.snapshot == i } set: { _ in editor.selectSnapshot(i) })
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
        }
        CommandMenu("Unit") {
            Button("Send to Unit…") { app.askWhereToSend() }.keyboardShortcut("u").disabled(!app.canSend)
            Divider()
            Button("Apply to the Slot") { Task { await app.apply() } }.keyboardShortcut(.return).disabled(!app.live.isApart || unit.isBusy)
            Divider()
            Button("Read Presets") { Task { await app.readUnit() } }.keyboardShortcut("r").disabled(!unit.isConnected || unit.isBusy)
            Button("Back Up Presets…") { Task { await app.backUp() } }.disabled(!unit.isConnected || unit.isBusy)
            Divider()
            Button("Global Settings…") { app.showsSettings = true }.keyboardShortcut("g").disabled(!unit.isConnected || unit.isBusy)
            Button("IRs and NAM Captures…") { openWindow(id: IRWindow.id) }.keyboardShortcut("i")
            Button("Captures from TONE3000…") { openWindow(id: ToneWindow.id) }.keyboardShortcut("t")
            Divider()
            Button("Open Backup…") { app.openBackup() }
            Button("Show Replaced Presets") { app.showReplaced() }
        }
        CommandGroup(before: .sidebar) {
            Toggle("Footswitches", isOn: shows(.switches)).keyboardShortcut("k", modifiers: [.command, .shift])
            Toggle("Command Center", isOn: shows(.commands)).keyboardShortcut("k")
            Toggle("Real Gear Names", isOn: Bindable(editor).realNames)
            if Artwork.shared.hasPictures { Toggle("Real Gear Pictures", isOn: Bindable(editor).realPictures) }
        }
    }
    /// macOS's own, but for the icon: it takes the small one, which leaves out the word EFFECTS.
    private func showAbout() {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath).copy() as! NSImage
        for r in icon.representations where r.pixelsWide < 128 { icon.removeRepresentation(r) }
        icon.size = .init(width: 64, height: 64)
        NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: icon])
        NSApp.activate()
    }
    /// A newer one shows in the window's bar.
    private func checkForUpdates() async {
        switch await app.updates.check() {
        case .newer(let v): editor.say("Version \(v) is out.")
        case .none(let v): editor.say("You have the latest version, \(v).")
        case .failed(let why): editor.say(why)
        }
    }
    private func shows(_ t: AppController.Tab) -> Binding<Bool> { Binding { app.tab == t } set: { app.tab = $0 ? t : .blocks } }
    private func shift(_ n: Int) {
        guard let p = editor.selectedPlace, (0..<Preset.slots).contains(p.slot + n) else { return }
        editor.move(p, to: .init(path: p.path, slot: p.slot + n))
    }
}

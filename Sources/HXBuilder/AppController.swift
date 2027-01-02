import AppKit
import HXCore
import HXUSB
import Observation
import UniformTypeIdentifiers

/// Opening, saving and quitting: what needs both the editor and the unit's presets, or a panel.
@MainActor @Observable final class AppController {
    let editor: Editor, unit: UnitLibrary, live: LiveEditing, favorites: Favorites
    /// Made when its window opens: it looks for the sign-in in the Keychain.
    @ObservationIgnored private(set) lazy var tones = {
        let t = ToneLibrary(unit: unit, folder: replacedFolder)
        t.willSave = { [unowned self] in irs.learn($0, true) }
        return t
    }()
    @ObservationIgnored private(set) lazy var irs = IRLibrary(unit: unit, folder: replacedFolder, defaults: editor.defaults) { [unowned self] in editor.library(unitFirmware ?? editor.firmware) }
    /// The sidebar's row that is open in the editor.
    private(set) var openRow: Int?
    /// Whether this row's preset has changes in the editor that aren't stored.
    func isUnsaved(row: Int) -> Bool { row == openRow && editor.hasChanges }
    private(set) var file: URL?
    enum Leaving { case save, discard, stay }
    /// Asks before changes are lost. The tests answer for themselves.
    @ObservationIgnored var confirm: (AppController) -> Leaving = { $0.askToSave() }
    /// The sheet for sending the preset to the unit.
    var showsSending = false
    /// The sheet that asks which firmware the unit runs.
    var showsFirmware = false
    /// What each unit runs, by serial number, as the person said.
    private var firmwares: [String: Firmware]
    /// What GitHub says of newer versions. Only the app itself asks when it opens.
    @ObservationIgnored var updates = Updates()
    /// The sheet with the unit's own settings.
    var showsSettings = false
    enum Tab { case blocks, switches, commands }
    /// The chain, or what takes its place: the footswitches, or Command Center.
    var tab = Tab.blocks
    /// The one picked in the Footswitches tab.
    var footswitch = 1
    @ObservationIgnored private let draftFile: URL?
    /// Where what was replaced on the unit is kept.
    @ObservationIgnored let replacedFolder: URL?
    @ObservationIgnored private var draftTask: Task<Void, Never>?

    init(editor: Editor, unit: UnitLibrary, draftFile: URL? = nil, replacedFolder: URL? = nil, favoritesFile: URL? = nil) {
        self.editor = editor; self.unit = unit; self.draftFile = draftFile; self.replacedFolder = replacedFolder
        firmwares = (editor.defaults.dictionary(forKey: Self.firmwaresKey) as? [String: String] ?? [:]).compactMapValues(Firmware.init)
        live = unit.liveEditing(editor)
        favorites = Favorites(file: favoritesFile, library: editor.library)
        live.followed = { [weak self] slot in
            guard let self else { return }
            unit.nowPlaying(slot)
            file = nil
            openRow = unit.source == .unit ? slot : nil
        }
        live.firmware = { [weak self] in self?.unitFirmware }
        live.holdsWork = { [weak self] in self?.holdsWork ?? true }
        unit.wasRead = { [weak self] in self?.goLive() }
        unit.arrived = { [weak self] in self?.unitArrived() }
        if let d = draftFile.flatMap({ try? Data(contentsOf: $0) }), let draft = try? JSONDecoder().decode(Editor.Draft.self, from: d) {
            editor.restore(draft)
        }
    }
    static func standard() throws -> AppController {
        // the app's first name, as in the Keychain: what is there stays found
        let dir = URL.applicationSupportDirectory.appending(path: "HX Preset Builder")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return AppController(editor: Editor(catalog: try .bundled()), unit: UnitLibrary(), draftFile: dir.appending(path: "draft.json"),
                             replacedFolder: dir.appending(path: "Replaced Presets"), favoritesFile: dir.appending(path: "Favorites.json"))
    }

    // MARK: The unit's firmware

    private static let firmwaresKey = "unitFirmware"
    /// What the unit that is plugged in runs; nil until the person says.
    var unitFirmware: Firmware? { unit.serial.flatMap { firmwares[$0] } }
    /// The person says what the unit runs, and the preset in the editor becomes one for it.
    func unitRuns(_ f: Firmware) {
        if let s = unit.serial {
            firmwares[s] = f
            // units without a number can't be told apart, so they're asked about every time
            editor.defaults.set(firmwares.filter { !$0.key.isEmpty }.mapValues(\.rawValue), forKey: Self.firmwaresKey)
        }
        editor.firmware = f
        goLive()
    }
    private func unitArrived() {
        if unit.serial == "" { firmwares[""] = nil }
        guard let f = unitFirmware else { return showsFirmware = true }
        if !editor.hasChanges { editor.firmware = f }           // it may take blocks out; what isn't saved stays as it is
    }
    /// Why the editor's preset can't go to this unit.
    var firmwareProblem: String? {
        guard let f = unitFirmware else { return "Choose which firmware the unit runs first: a preset made for another one can lock it up." }
        return editor.preset.firmware == f ? nil : "This preset is for the \(editor.preset.firmware.label), and the unit runs the \(f.label). Choose that one under Unit runs."
    }
    /// Whether it's known what the unit runs. Asks when it isn't.
    private func knowsFirmware() -> Bool {
        if unitFirmware == nil { showsFirmware = true }
        return unitFirmware != nil
    }

    // MARK: Presets

    func open(row: Int) {
        // live, the unit goes to it too, and the editor follows
        if live.isOn, unit.source == .unit {
            if row == live.slot { if row != openRow { leave { self.live.readAgain() } }; return }
            if unit.presets.first(where: { $0.id == row })?.bytes != nil { leave { self.live.load(row) } }
            return
        }
        guard row != openRow, let p = unit.presets.first(where: { $0.id == row }), let bytes = p.bytes else { return }
        leave {
            self.attempt {
                try self.editor.open(bytes, name: p.entry.name, slot: p.id)
                self.openRow = row; self.file = nil
            }
        }
    }
    func new() {
        leave {
            self.editor.new()
            self.openRow = nil; self.file = nil
        }
    }
    func openFile() {
        guard let url = pick("Open a preset saved by this app or the web preset builder, or an .hlx from HX Edit.", [.json, .helix]) else { return }
        open(file: url)
    }
    func open(file url: URL) {
        leave {
            self.attempt {
                let isHelix = url.pathExtension.lowercased() == "hlx"
                try self.editor.open(file: Data(contentsOf: url), isHelix: isHelix)
                self.openRow = nil; self.file = isHelix ? nil : url     // saving makes a file of the app's own
            }
        }
    }
    /// Where Save puts the preset: the file it came from, or the unit. On the Mac only while there is no unit.
    enum Destination: Equatable { case file(URL), slot(Int), anySlot, newFile }
    var destination: Destination {
        if let file { return .file(file) }
        guard unit.isConnected, unit.source == .unit else { return .newFile }
        if live.state == .on, let s = live.slot, live.isInStep || editor.preset.unitSlot == s { return .slot(s) }
        return .anySlot
    }
    var saveTitle: String {
        switch destination {
        case .slot(let s): "Save in \(PresetEntry.slot(s))"
        case .anySlot: "Save on the Unit…"
        case .file: "Save"
        case .newFile: "Save to File…"
        }
    }
    /// True once the changes are kept. `asks`: before a slot is stored and loaded again.
    @discardableResult func save(asks: Bool = true) async -> Bool {
        switch destination {
        case .file(let url): return write(url)
        case .newFile: return saveToFile()
        case .slot, .anySlot: break
        }
        guard !unit.isBusy, live.state != .starting else { editor.say("The unit is busy. Try again in a moment."); return false }
        await live.finish()
        guard case .slot(let slot) = destination else { askWhereToSend(); return false }
        guard editor.hasChanges || !live.isInStep else { editor.say("\(PresetEntry.slot(slot)) already has it."); return true }
        if live.isInStep { await saveLive() } else { await apply(asks: asks) }
        return !editor.hasChanges
    }
    @discardableResult func saveToFile() -> Bool {
        guard let url = place("\(editor.preset.name).json", "Save Preset on the Mac") else { return false }
        return write(url)
    }
    /// Of a preset from the unit it's only a copy: its changes still have to be saved there.
    func write(_ url: URL) -> Bool {
        attempt {
            try editor.fileData().write(to: url, options: .atomic)
            if openRow == nil || unit.source != .unit { editor.markSaved(); file = url } else { editor.say("A copy is in \(url.lastPathComponent), on the Mac.") }
        }
    }

    /// An .hlx for HX Edit, after telling what it can't hold.
    func exportHelix() {
        attempt {
            let (data, leftOut) = try editor.preset.helixFile(editor.lib)
            if !leftOut.isEmpty {
                let a = NSAlert()
                a.messageText = "HX Edit's files can't hold all of this preset"
                a.informativeText = "Left out: \(leftOut.joined(separator: "; ")).\n\nSave keeps everything, in a file for this app and the web preset builder."
                a.addButton(withTitle: "Export Without Them"); a.addButton(withTitle: "Cancel")
                guard a.runModal() == .alertFirstButtonReturn else { return }
            }
            guard let url = place("\(editor.preset.name).hlx", "Export for HX Edit", .helix) else { return }
            try data.write(to: url, options: .atomic)
            editor.say("Exported \(url.lastPathComponent).")
        }
    }

    // MARK: Sending

    func askWhereToSend() { if knowsFirmware() { showsSending = true } }
    var canSend: Bool { unit.isConnected && unit.source == .unit && !unit.isBusy }
    /// Where the preset would go when nobody says otherwise: back to its slot, or to the first empty one.
    var suggestedSlot: Int? {
        if openRow != nil, let s = editor.preset.unitSlot, unit.presets.contains(where: { $0.id == s }) { return s }
        return unit.presets.first(where: \.isBlank)?.id ?? unit.presets.first?.id
    }

    /// Stores the preset in a slot of the unit, keeping a copy of what it replaces. Throws what went wrong.
    func send(to slot: Int, loads: Bool) async throws {
        guard let there = unit.presets.first(where: { $0.id == slot }), let folder = replacedFolder else { throw USBError.refused("There's nowhere to keep a copy of what would be replaced.") }
        if let firmwareProblem { throw USBError.refused(firmwareProblem) }
        let preset = editor.preset
        let sent = try await unit.send(Sending(preset, editor.lib, to: slot, replacing: there.bytes, loads: loads), keepCopy: Self.copy(there.entry, in: folder))
        editor.markSent(preset, as: sent.bytes, in: slot)
        openRow = slot; file = nil
        let at = PresetEntry.slot(slot)
        editor.say(sent.loadProblem.map { "Stored in \(at), but it isn't playing: \($0)" } ?? (sent.loaded ? "Stored in \(at), and playing." : "Stored in \(at)."))
    }
    private static func copy(_ entry: PresetEntry, in folder: URL) -> @Sendable ([UInt8]) throws -> Void {
        { bytes in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let time = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
            let name = "\(time) \(entry.slot) \(entry.name).json".replacing(/[\/:]/, with: "-")
            try Backup([.init(entry, bytes)], why: "replaced by another preset").fileData().write(to: folder.appending(path: name), options: .withoutOverwriting)
        }
    }

    // MARK: Copying from slot to slot

    /// A preset of the unit, as its slot holds it, to paste in another.
    struct Copied: Equatable { let name: String, bytes: [UInt8], serial: String? }
    private(set) var copied: Copied?
    /// Asks before a preset is replaced: title, explanation, and the button that goes on. The tests answer for themselves.
    @ObservationIgnored var confirmReplacing: (String, String, String) -> Bool = { title, text, button in
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.addButton(withTitle: button); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
    func copy(row: Int) {
        guard unit.source == .unit, let p = unit.presets.first(where: { $0.id == row }), let bytes = p.bytes else { return }
        copied = Copied(name: p.entry.name, bytes: bytes, serial: unit.serial)
        editor.say(row == openRow && editor.hasChanges ? "Copied “\(p.entry.name)” as \(p.entry.slot) holds it, without the changes that aren't saved." : "Copied “\(p.entry.name)”.")
    }
    /// Only on the unit it came from: another may run another firmware.
    var canPaste: Bool { canSend && copied != nil && copied?.serial == unit.serial }
    func paste(row: Int) async {
        guard canPaste, let c = copied else { return }
        await put(in: row, asking: { "Replace “\($0.name)” in \($0.slot) with “\(c.name)”?" }, "Replace", done: "Pasted “\(c.name)” in") { lib, there, plays in
            try Sending(Preset.read(PresetBlob(c.bytes), name: c.name, lib).preset, lib, to: row, replacing: there, loads: plays)
        }
    }
    /// A preset dragged onto another slot: the two change places, and onto an empty one it moves there. The unit goes on playing the
    /// preset it played, in its new slot.
    func canMove(row: Int, to other: Int) -> Bool {
        canSend && row != other && unit.presets.contains { $0.id == row && !$0.isBlank } && unit.presets.contains { $0.id == other }
    }
    func move(row: Int, to other: Int) {
        guard canMove(row: row, to: other), knowsFirmware() else { return }
        if openRow == row || openRow == other { leave { Task { await self.exchange(row, other) } } } else { Task { await exchange(row, other) } }
    }
    func exchange(_ row: Int, _ other: Int) async {
        guard canMove(row: row, to: other), let folder = replacedFolder, let f = unitFirmware,
              let a = unit.presets.first(where: { $0.id == row }), let b = unit.presets.first(where: { $0.id == other }), let bytes = a.bytes else { return }
        let from = a.entry, to = b.entry, lib = editor.library(f), playing = live.slot ?? unit.loaded, open = openRow
        guard b.isBlank ? confirmReplacing("Move “\(from.name)” from \(from.slot) to \(to.slot)?", "\(from.slot) is left empty. A copy is kept of what it holds now.", "Move")
            : confirmReplacing("Swap “\(from.name)” and “\(to.name)”?", "\(from.slot) and \(to.slot) change places. A copy is kept of both.", "Swap") else { return }
        do {
            func sending(_ bytes: [UInt8], _ e: PresetEntry, to slot: Int, replacing: [UInt8]?) throws -> Sending {
                try Sending(Preset.read(PresetBlob(bytes), name: e.name, lib).preset, lib, to: slot, replacing: replacing, loads: playing == e.index)
            }
            let first = try sending(bytes, from, to: other, replacing: b.bytes)
            let second = try b.isBlank ? .clearing(row, lib, replacing: bytes, loads: playing == other) : sending(b.bytes!, to, to: row, replacing: bytes)
            let copyA = Self.copy(from, in: folder), copyB = Self.copy(to, in: folder)
            let done = try await unit.exchange(first, second) { slot, bytes in try (slot == from.index ? copyA : copyB)(bytes) }
            if live.isOn { if playing == row || playing == other { live.readAgain() } } else if open == row || open == other { openRow = nil }
            if let why = done.failure {
                editor.say("“\(from.name)” is in \(to.slot) now, but \(from.slot) couldn't be changed: \(why.localizedDescription)" + (b.isBlank ? "" : " A copy of “\(to.name)” is in Replaced Presets."))
            } else {
                editor.say((b.isBlank ? "Moved “\(from.name)” to \(to.slot)." : "Swapped \(from.slot) and \(to.slot).") + (done.loadProblem.map { " It isn't playing: \($0)" } ?? ""))
            }
        } catch { editor.say(error.localizedDescription) }
    }
    /// Leaves an empty preset in a slot, named as the unit names those. No request that empties one is known.
    func clear(row: Int) async {
        guard canSend, unit.presets.first(where: { $0.id == row })?.isBlank == false else { return }
        await put(in: row, asking: { "Clear “\($0.name)” from \($0.slot)?" }, "Clear", done: "Cleared") { .clearing(row, $0, replacing: $1, loads: $2) }
    }
    /// Starts a preset in an empty slot: it's stored there without blocks, and opened as any other, so live the unit goes to it.
    func newPreset(in row: Int) {
        guard canSend, unit.presets.first(where: { $0.id == row })?.isBlank == true, knowsFirmware(), let f = unitFirmware else { return }
        leave { Task { await self.start(in: row, f) } }
    }
    private func start(in row: Int, _ f: Firmware) async {
        guard let there = unit.presets.first(where: { $0.id == row }), there.isBlank else { return }
        do {
            var bytes = there.bytes
            if bytes == nil { bytes = try await unit.send(.clearing(row, editor.library(f), replacing: nil, loads: false), keepCopy: { _ in }).bytes.bytes }
            if live.isOn { if row == live.slot { live.readAgain() } else { live.load(row) } } else if let bytes {
                editor.firmware = f
                try editor.open(bytes, name: Preset(firmware: f).name, slot: row)
                openRow = row; file = nil
            }
            editor.say("A new preset in \(there.entry.slot).")
        } catch { editor.say(error.localizedDescription) }
    }
    private func put(in row: Int, asking title: (PresetEntry) -> String, _ button: String, done: String, _ make: (ModelLibrary, [UInt8]?, Bool) throws -> Sending) async {
        guard let there = unit.presets.first(where: { $0.id == row }), let folder = replacedFolder, knowsFirmware(), let f = unitFirmware else { return }
        let at = there.entry.slot, isPlaying = row == (live.slot ?? unit.loaded), loses = row == openRow && editor.hasChanges
        if !there.isBlank || loses {
            guard confirmReplacing(title(there.entry), "A copy is kept of what \(at) holds now.\(loses ? " The changes in the editor that aren't saved are lost." : "")", button) else { return }
        }
        do {
            let sent = try await unit.send(make(editor.library(f), there.bytes, isPlaying), keepCopy: Self.copy(there.entry, in: folder))
            if live.isOn { if isPlaying { live.readAgain() } } else if openRow == row { openRow = nil }
            editor.say("\(done) \(at)." + (sent.loadProblem.map { " It isn't playing: \($0)" } ?? ""))
        } catch { editor.say(error.localizedDescription) }
    }

    // MARK: Live

    /// Live editing goes on by itself, as in HX Edit, until it's turned off; the next launch has it on again.
    var staysLive = true
    /// Changes, or a preset that came from a file.
    private var holdsWork: Bool { editor.hasChanges || file != nil || (editor.preset.unitSlot == nil && !editor.preset.blocks.isEmpty) }
    /// Once the unit is read and its firmware is known. What the editor has isn't lost, nor sent.
    private func goLive() {
        guard staysLive, !live.isOn, canSend, let f = unitFirmware else { return }
        if !holdsWork { editor.firmware = f }
        live.start(keepsWork: true)
    }
    var canGoLive: Bool { live.isOn || canSend }
    func toggleLive() async {
        if live.isOn { staysLive = false; return await live.stop() }
        guard knowsFirmware() else { return }
        leave {
            self.staysLive = true
            if let f = self.unitFirmware { self.editor.firmware = f }
            self.live.start()
        }
    }
    /// Stores the editor's preset in the slot the unit plays, and loads it again.
    func apply(asks: Bool = true) async {
        if let firmwareProblem { return editor.say(firmwareProblem) }
        guard let slot = live.slot, !asks || confirmApplying(slot) else { return }
        do { try await send(to: slot, loads: true) } catch { editor.say(error.localizedDescription) }
    }
    /// Stores what the unit plays, live changes included.
    func saveLive() async {
        await live.finish()
        guard live.isInStep, let slot = live.slot, let folder = replacedFolder, let there = unit.presets.first(where: { $0.id == slot }) else { return }
        let preset = editor.preset, name = Sending(preset, editor.lib, to: slot, replacing: nil, loads: false).name
        do {
            let bytes = try await unit.savePlaying(as: name, in: slot, keepCopy: Self.copy(there.entry, in: folder))
            editor.markSent(preset, as: bytes, in: slot)
            editor.say("Saved in \(PresetEntry.slot(slot)).")
        } catch { editor.say(error.localizedDescription) }
    }
    private static let applies = "appliesWithoutAsking"
    /// The tests answer for themselves.
    @ObservationIgnored var confirmApplying: @MainActor (Int) -> Bool = AppController.confirmApply
    private static func confirmApply(_ slot: Int) -> Bool {
        if UserDefaults.standard.bool(forKey: applies) { return true }
        let a = NSAlert(), at = PresetEntry.slot(slot)
        a.messageText = "Store this preset in \(at) and load it again?"
        a.informativeText = "It replaces what \(at) holds, of which a copy is kept, and the sound stops for a moment."
        a.showsSuppressionButton = true
        a.addButton(withTitle: "Apply"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        if a.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: applies) }
        return true
    }
    func showReplaced() {
        guard let f = replacedFolder else { return }
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        NSWorkspace.shared.open(f)
    }

    // MARK: Backups

    func backUp() async {
        await unit.read()
        guard unit.source == .unit, unit.state == .idle else { return }
        openRowStillMatches()
        let day = Date.now.formatted(.iso8601.year().month().day())
        guard let url = place("hx-effects-presets-backup-\(day).json", "Back Up Presets") else { return }
        attempt {
            try unit.backup().write(to: url, options: .atomic)
            editor.say("Backed up \(unit.presets.filter { $0.bytes != nil }.count) presets.")
        }
    }
    func openBackup() {
        guard let url = pick("Open a backup of the unit's presets.") else { return }
        attempt {
            try unit.open(backup: Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
            openRow = nil
        }
    }
    func readUnit() async {
        if case .file = unit.source { openRow = nil }
        await unit.read()
        openRowStillMatches()
    }
    /// A slot that now holds another preset isn't the one in the editor.
    private func openRowStillMatches() {
        if let r = openRow, unit.presets.first(where: { $0.id == r })?.bytes == nil { openRow = nil }
    }

    // MARK: Leaving

    /// Goes on to something else, once what isn't saved is, or may be lost.
    private func leave(_ go: @escaping @MainActor () -> Void) {
        guard editor.hasChanges else { return go() }
        switch confirm(self) {
        case .discard: go()
        case .stay: break
        case .save: Task { if await save(asks: false) { go() } }
        }
    }
    private func askToSave() -> Leaving {
        let a = NSAlert()
        a.messageText = "Save the changes to “\(editor.preset.name)”?"
        a.informativeText = "They'll be lost if you open another preset without saving them."
        if case .slot = destination { a.informativeText += " A copy is kept of what the slot holds now." }
        for b in [saveTitle, "Don't Save", "Cancel"] { a.addButton(withTitle: b) }
        switch a.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .stay
        }
    }

    /// What's in the editor is kept as it is for the next launch, so quitting doesn't ask.
    func saveDraft(now: Bool = false) {
        guard let draftFile else { return }
        draftTask?.cancel()
        if now { try? JSONEncoder().encode(editor.draft).write(to: draftFile, options: .atomic); return }
        draftTask = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { saveDraft(now: true) }
        }
    }

    @discardableResult private func attempt(_ work: () throws -> Void) -> Bool {
        do { try work(); return true } catch { editor.say(error.localizedDescription); return false }
    }
    private func pick(_ message: String, _ types: [UTType] = [.json]) -> URL? {
        let p = NSOpenPanel()
        p.allowedContentTypes = types; p.message = message
        return p.runModal() == .OK ? p.url : nil
    }
    private func place(_ name: String, _ title: String, _ type: UTType = .json) -> URL? {
        let p = NSSavePanel()
        p.allowedContentTypes = [type]; p.nameFieldStringValue = name.replacing("/", with: "-"); p.title = title
        return p.runModal() == .OK ? p.url : nil
    }
}

extension UTType {
    /// HX Edit's preset files.
    static let helix = UTType(filenameExtension: "hlx") ?? .data
}

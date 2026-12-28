import AppKit
import AVFoundation
import HXCore
import HXUSB
import Observation
import UniformTypeIdentifiers

/// A file as what goes in an IR slot: a capture for NAM A2 Lite (.nam), or an IR (.wav, .aif) as HX Edit describes it: 48 kHz,
/// mono, 2,048 samples, the left channel of a stereo one, cut or filled with silence. The level is the file's.
struct SlotFile {
    static let types = [UTType(filenameExtension: "nam") ?? .data, .wav, .aiff]
    struct Failure: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }
    let name: String, samples: [UInt8]
    /// What the person should know about it.
    var note: String?

    init(_ url: URL) throws {
        name = url.deletingPathExtension().lastPathComponent
        if url.pathExtension.lowercased() == "nam" {
            let c = try NAMCapture(file: Data(contentsOf: url))
            samples = try c.samples(); note = c.warning
            return
        }
        guard let f = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) else { throw Failure("It isn't a sound file.") }
        let rate = f.processingFormat.sampleRate, wanted = AVAudioFrameCount(Double(Self.count) * rate / 48000 + 64)
        guard rate >= 8000, f.length > 0, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: wanted) else { throw Failure("It isn't an IR: it's empty.") }
        try f.read(into: b, frameCount: wanted)
        var x = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
        if rate != 48000 { x = Self.resampled(x, from: rate) }
        x = Array(x.prefix(Self.count))
        guard x.allSatisfy(\.isFinite), x.contains(where: { $0 != 0 }) else { throw Failure("It isn't an IR: there's no sound in its beginning.") }
        x += Array(repeating: 0, count: Self.count - x.count)
        samples = x.flatMap { v in withUnsafeBytes(of: v.bitPattern.littleEndian) { Array($0) } }
        if Double(f.length) / rate > 2 { note = "It lasts \((Double(f.length) / rate).formatted(.number.precision(.fractionLength(1)))) s, and only its first 0.04 s are used: is it an IR?" }
    }
    private static let count = 2048
    /// At 48 kHz (a windowed sinc), as loud as it was when something is played through it.
    static func resampled(_ x: [Float], from rate: Double) -> [Float] {
        let step = rate / 48000, cut = min(1, 1 / step), half = 32 / cut
        return (0..<min(count, Int((Double(x.count) / step).rounded(.up)))).map { n in
            let t = Double(n) * step
            var sum = 0.0
            for k in max(0, Int((t - half).rounded(.up)))...max(0, min(x.count - 1, Int(t + half))) where k < x.count {
                let d = t - Double(k), a = .pi * d * cut
                sum += Double(x[k]) * cut * (d == 0 ? 1 : sin(a) / a) * (0.5 + 0.5 * cos(.pi * d / half))
            }
            return Float(sum * step)
        }
    }
}

/// Copies of what IR slots held, as .wav files that HX Edit and this app import.
func irCopies(in folder: URL?) throws -> @Sendable (IREntry, [UInt8]) throws -> Void {
    guard let folder else { throw USBError.refused("There's nowhere to keep a copy of what would be replaced.") }
    return { e, samples in
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "IR \(e.slot) \(e.name) \(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true)))".replacing("/", with: "-").replacing(":", with: ".")
        try irWave(samples).write(to: folder.appending(path: name + ".wav"), options: .withoutOverwriting)
    }
}

/// The unit's 128 IR slots: what they hold, which presets use them, and changing them.
@MainActor @Observable final class IRLibrary {
    private(set) var status = ""
    private(set) var isProblem = false
    private(set) var isBusy = false
    /// Names of the presets that use each slot.
    private(set) var users: [Int: [String]] = [:]
    /// Whether what a slot holds is a capture, by its MD5.
    private var kinds: [String: Bool]

    @ObservationIgnored private let unit: UnitLibrary
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let library: () -> ModelLibrary
    /// Title, explanation, and the button that goes on. The tests answer for themselves.
    @ObservationIgnored var confirm: (String, String, String) -> Bool = { title, text, button in
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.addButton(withTitle: button); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
    private static let kindsKey = "irSlotKinds"

    /// `library`: the models of the unit's firmware, to read its presets with.
    init(unit: UnitLibrary, folder: URL?, defaults: UserDefaults = .standard, library: @escaping () -> ModelLibrary) {
        self.unit = unit; self.folder = folder; self.defaults = defaults; self.library = library
        kinds = defaults.dictionary(forKey: Self.kindsKey) as? [String: Bool] ?? [:]
    }

    var canChange: Bool { unit.isConnected && unit.irEntries != nil && !unit.isBusy && !isBusy }
    /// Nil for an empty slot.
    func entry(_ slot: Int) -> IREntry? { unit.irEntries?.first { $0.slot == slot && !$0.md5.isEmpty } }
    func isNAM(_ slot: Int) -> Bool? { entry(slot).flatMap { kinds[$0.md5] } }

    struct Choice: Identifiable, Equatable { var id: Int, title: String }
    /// What a block can pick: the captures for NAM, the IRs for the others, what isn't known yet, and always what it has now.
    /// Nil when the unit wasn't read.
    func choices(nam: Bool, in slots: ClosedRange<Int>, now: Int) -> [Choice]? {
        guard unit.irEntries != nil else { return nil }
        return slots.compactMap { s in
            let e = entry(s), isOther = isNAM(s) == !nam
            guard s == now || (e != nil && !isOther) else { return nil }
            return Choice(id: s, title: "\(s)  \(e?.name ?? "(empty)")" + (isOther ? nam ? " (an IR)" : " (a NAM capture)" : ""))
        }
    }

    /// Finds out what isn't known: what kind each slot's content is, and who uses it.
    func look() async {
        let presets = unit.source == .unit ? unit.presets : [], lib = library()
        users = await Task.detached { Self.users(of: presets, lib) }.value
        let unknown = (unit.irEntries ?? []).filter { !$0.md5.isEmpty && kinds[$0.md5] == nil }
        guard canChange, !unknown.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        do { for (slot, s) in try await unit.samples(of: unknown) { if let e = unknown.first(where: { $0.slot == slot }) { learn(e.md5, NAMCapture.isOne(s)) } } } catch { tell(error) }
    }
    func learn(_ md5: String, _ isNAM: Bool) {
        kinds[md5] = isNAM
        defaults.set(kinds, forKey: Self.kindsKey)
    }
    nonisolated static func users(of presets: [UnitLibrary.Stored], _ lib: ModelLibrary) -> [Int: [String]] {
        var out: [Int: [String]] = [:]
        for p in presets {
            guard let b = p.bytes, let blob = try? PresetBlob(b), let preset = try? Preset.read(blob, name: p.entry.name, lib).preset else { continue }
            var slots: Set<Int> = []
            for block in preset.blocks {
                for k in lib[block.model]?.knobs ?? [] where k.picksIR && (block.stereo || !k.stereoOnly) {
                    slots.insert(Int(block.value(k).double))
                    switch block.controllers[k.id] {
                    case .snapshots(let v)?: slots.formUnion(v.map { Int($0.double) })
                    case .range(_, let lo, let hi, _)?: slots.formUnion([Int(lo.double), Int(hi.double)])
                    case nil: break
                    }
                }
            }
            for s in slots { out[s, default: []].append("\(p.entry.slot) \(p.entry.name)") }
        }
        return out
    }
    /// "" when nobody uses it.
    private func warning(_ slots: [Int]) -> String {
        var names: [String] = []
        for n in slots.flatMap({ users[$0] ?? [] }) where !names.contains(n) { names.append(n) }
        guard !names.isEmpty else { return "" }
        return " Used by \(names.prefix(6).joined(separator: ", "))\(names.count > 6 ? " and \(names.count - 6) more" : "")."
    }

    // MARK: Changing them

    /// Files go to `target` (a single one), or to the first empty slots: captures to 1-21, which NAM reaches, and IRs after
    /// those while there is room.
    func add(_ files: [URL], to target: Int? = nil) async {
        guard canChange, !files.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        say("Reading \(files.count == 1 ? "“\(files[0].lastPathComponent)”" : "\(files.count) files")…")
        var plan: [(new: SlotCapture, slot: Int, old: IREntry?)] = [], notes: [String] = [], left: [String] = []
        for url in files {
            let read = await Task.detached { Result { try SlotFile(url) } }.value, file = url.lastPathComponent
            guard case .success(let f) = read else {
                if case .failure(let e) = read { left.append("“\(file)”: \(e.localizedDescription)") }
                continue
            }
            let new = SlotCapture(name: f.name, samples: f.samples)
            if let there = unit.irEntries?.first(where: { $0.md5 == new.md5 }) { left.append("“\(file)” is in slot \(there.slot) already."); continue }
            if plan.contains(where: { $0.new.md5 == new.md5 }) { continue }
            let order = new.isNAM ? Array(SlotCapture.slots) : Array(22...128) + Array(1...21)
            guard let slot = (files.count == 1 ? target : nil) ?? order.first(where: { s in entry(s) == nil && !plan.contains { $0.slot == s } }) else {
                left.append("“\(file)”: " + (new.isNAM ? "slots 1 to 21, the ones NAM A2 Lite plays, are all taken." : "every slot is taken.") + " Delete something, or drop it on the slot to replace.")
                continue
            }
            guard !new.isNAM || SlotCapture.slots.contains(slot) else { left.append("“\(file)” is a capture, and NAM A2 Lite only plays slots 1 to 21."); continue }
            plan.append((new, slot, entry(slot)))
            if let n = f.note { notes.append("“\(file)”: \(n)") }
        }
        if let p = plan.first, let old = p.old {
            guard confirm("Replace “\(old.name)” in slot \(p.slot) with “\(p.new.name)”?", "A copy is kept on this Mac.\(warning([p.slot]))", "Replace") else { return say("Nothing changed.") }
        }
        guard !plan.isEmpty else { return say(left.joined(separator: "\n"), problem: true) }
        do {
            let keep = try irCopies(in: folder), work = plan
            say("Sending \(plan.count == 1 ? "“\(plan[0].new.name)” to slot \(plan[0].slot)" : "\(plan.count) files")…")
            try await unit.changeIRs { s in for p in work { try s.store(p.new, in: p.slot, expecting: p.old?.md5 ?? "", keepCopy: keep) } }
            for p in plan { learn(p.new.md5, p.new.isNAM) }
            let done = plan.map { "“\($0.new.name)” is in slot \($0.slot)" + ($0.new.isNAM ? ": NAM A2 Lite, Model \($0.slot)." : ".") }
            say((done + notes + left).joined(separator: "\n"), problem: !left.isEmpty)
        } catch { tell(error) }
    }
    func rename(_ slot: Int, to name: String) async {
        guard canChange, let e = entry(slot), let name = SlotCapture.name(name), name != e.name else { return }
        await change("Renaming slot \(slot)…", "Slot \(slot) is “\(name)” now.") { try $0.rename(slot: slot, to: name, expecting: e.md5) }
    }
    func delete(_ slots: Set<Int>) async {
        let gone = slots.sorted().compactMap(entry)
        guard canChange, let first = gone.first else { return }
        let what = gone.count == 1 ? "“\(first.name)” from slot \(first.slot)" : "\(gone.count) IRs and captures"
        guard confirm("Delete \(what)?", "\(gone.count == 1 ? "A copy is" : "Copies are") kept on this Mac, in Replaced Presets.\(warning(gone.map(\.slot)))", "Delete") else { return }
        do {
            let keep = try irCopies(in: folder)
            await change("Deleting \(what)…", "Deleted \(what).") { s in for e in gone { try s.remove(slot: e.slot, expecting: e.md5, keepCopy: keep) } }
        } catch { tell(error) }
    }
    /// A .wav that this app and HX Edit import.
    func export(_ slot: Int, to url: URL) async {
        guard canChange, let e = entry(slot) else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            guard let s = try await unit.samples(of: [e])[slot] else { return }
            try irWave(s).write(to: url, options: .atomic)
            say("Exported \(url.lastPathComponent).")
        } catch { tell(error) }
    }
    private func change(_ doing: String, _ done: String, _ work: @escaping @Sendable (UnitSession) throws -> Void) async {
        isBusy = true
        defer { isBusy = false }
        say(doing)
        do { try await unit.changeIRs(work); say(done) } catch { tell(error) }
    }
    private func say(_ s: String, problem: Bool = false) { status = s; isProblem = problem }
    private func tell(_ e: Error) { say(e.localizedDescription, problem: true) }
}

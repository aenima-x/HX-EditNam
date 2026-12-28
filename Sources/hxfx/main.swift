import Foundation
import HXCore
import HXUSB

let usage = """
usage: hxfx list                         the presets on the unit
       hxfx current                      the preset loaded on the unit
       hxfx irs                          the IRs on the unit
       hxfx settings                     the levels of the inputs and outputs, and every setting of the unit by number
       hxfx backup FILE.json             save every preset to a new file
       hxfx check FILE.json [FIRMWARE]   open every preset of a backup and build it again (stock, nam, amps, full)
It only reads the unit. Quit HX Edit first.
"""
func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

// Ctrl-C ends the session properly: a session cut off halfway can leave the unit's USB stuck
signal(SIGINT, SIG_IGN)
func onUnit<T: Sendable>(_ work: @escaping @Sendable (UnitSession) throws -> T) async throws -> T {
    let task = Task { try await HXUnit.shared.session(work) }
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    interrupt.setEventHandler { task.cancel() }
    interrupt.resume()
    defer { interrupt.cancel() }
    let result = await task.result
    try? await Task.sleep(for: .milliseconds(1500))         // the pause the unit needs before the next run
    return try result.get()
}

let args = Array(CommandLine.arguments.dropFirst())
do {
    switch (args.first, args.count) {
    case ("list", 1):
        let (list, current) = try await onUnit { (try $0.presetList(), try $0.current()) }
        for p in list { print("\(p.index == current.index ? "▶" : " ") \(p.slot.padding(toLength: 4, withPad: " ", startingAt: 0))\(p.name)") }
    case ("current", 1):
        let (p, bytes) = try await onUnit { (try $0.current(), try $0.runningPreset()) }
        print("\(p.slot) \(p.name) (\(bytes.count) bytes)")
    case ("irs", 1):
        for ir in try await onUnit({ try $0.irList() }) where !ir.md5.isEmpty { print("\(ir.slot)\t\(ir.name)\t\(ir.md5)") }
    case ("settings", 1):
        let (levels, all) = try await onUnit { s in (try GlobalSetting.allCases.map { ($0.label, try s.isLine($0)) }, try s.globals()) }
        for (label, value) in levels { print("\(label): \(value ? "Line" : "Instrument")") }
        for v in all { print("\(v.group) \(v.number) = \(v.value)") }
    case ("backup", 2):
        let file = URL(filePath: args[1])
        if FileManager.default.fileExists(atPath: file.path) { fail("\(args[1]) exists already.") }
        let b = try await onUnit { try $0.backup { n, of in print("\r\(n) of \(of)", terminator: ""); fflush(stdout) } }
        try b.fileData().write(to: file, options: .withoutOverwriting)
        print("\nSaved \(b.presets.count) presets to \(file.path)")
    case ("check", 2), ("check", 3):
        guard let fw = args.count == 3 ? Firmware(rawValue: args[2]) : .amps else { fail(usage) }
        try check(Backup.open(Data(contentsOf: URL(filePath: args[1]))), fw)
    default: fail(usage)
    }
} catch { fail(error.localizedDescription) }

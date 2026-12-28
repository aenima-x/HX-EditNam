import Foundation
import HXCore
import HXUSB

/// Opens every preset of a backup in the editor's form, builds it again on its own bytes, and says what didn't survive.
func check(_ backup: Backup, _ firmware: Firmware) throws {
    let lib = ModelLibrary(try Catalog.bundled(), firmware: firmware)
    var identical = 0, same = 0, notes = 0, paths: [String: Set<String>] = [:]
    print("\(backup.presets.count) presets, as the \(firmware.label) would open them\n")
    for item in backup.presets {
        func note(_ s: String) { notes += 1; print("\(item.slot) \(item.name): \(s)") }
        do {
            let blob = try PresetBlob(item.bytes ?? []), body = try blob.body()
            if MessagePack.encode(body) != Array(blob.bytes.suffix(MessagePack.encode(body).count)) { paths["(wide numbers)", default: []].insert(item.slot) }
            let read = try Preset.read(blob, name: item.name, lib)
            if read.unknownBlocks > 0 { note("\(read.unknownBlocks) block(s) this firmware doesn't have") }
            if read.skippedBlocks > 0 { note("\(read.skippedBlocks) block(s) at places the editor doesn't know") }
            if read.movedBlocks > 0 { note("\(read.movedBlocks) block(s) moved so that each place holds one") }
            guard !read.preset.blocks.isEmpty else { note("no blocks: only sent as it is"); continue }
            var irs: [Int: String] = [:]
            for b in body[0]?[22]?.array ?? [] {
                if let d = b[20], let md5 = d[27]?.text ?? d[24]?[27]?.text, let slot = d[11]?[4]?[0]?.int { irs[slot] = md5 }
            }
            guard try read.preset.unitBytes(orOn: blob, lib) == blob.withRouting() else { note("an unchanged preset wouldn't be sent as it is"); continue }
            for s in read.notKept { note("not kept when changed: \(s)") }
            let built = try read.preset.unitBytes(orOn: blob, lib, irMD5s: irs, rebuilding: true)
            var again = try Preset.read(built, name: item.name, lib).preset
            again.base = read.preset.base
            if again == read.preset { same += 1 } else { note("reads back differently once built") }
            if built == blob { identical += 1 } else {
                for p in differences(body, try built.body()) { paths[p, default: []].insert(item.slot) }
            }
        } catch { note("\(error)") }
    }
    print("\nBuilt again: \(same) of \(backup.presets.count) hold the same preset, \(identical) of them byte for byte.")
    if !paths.isEmpty { print("\nWhere the bytes differ (section path, * = any index): presets") }
    for (p, s) in paths.sorted(by: { ($1.value.count, $0.key) < ($0.value.count, $1.key) }) { print("  \(p): \(s.count) (\(s.sorted().prefix(6).joined(separator: " ")))") }
}

private func differences(_ a: MPValue, _ b: MPValue, _ path: String = "") -> Set<String> {
    if a == b { return [] }
    switch (a, b) {
    case let (.array(x), .array(y)) where x.count == y.count:
        return zip(x, y).reduce(into: []) { $0.formUnion(differences($1.0, $1.1, path + "/*")) }
    case let (.map(x), .map(y)):
        var out: Set<String> = []
        let keys = (x + y).reduce(into: [Int]()) { l, p in if let k = p.key.int, !l.contains(k) { l.append(k) } }
        for k in keys {
            switch (a[k], b[k]) {
            case let (p?, q?): out.formUnion(differences(p, q, path + "/\(k)"))
            case (_?, nil): out.insert(path + "/\(k) dropped")
            default: out.insert(path + "/\(k) added")
            }
        }
        return out.isEmpty ? [path + " (key order)"] : out
    default:
        func kind(_ v: MPValue) -> String {
            switch v { case .null: "null"; case .bool: "bool"; case .int: "int"; case .float: "float"; case .raw: "text"; case .array(let a): "list of \(a.count)"; case .map: "map" }
        }
        return [path + (kind(a) == kind(b) ? " (\(kind(a)))" : " (\(kind(a)) -> \(kind(b)))")]
    }
}

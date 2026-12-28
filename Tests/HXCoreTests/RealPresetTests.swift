import Foundation
@testable import MadeUpUnit
import Testing
@testable import HXCore

/// Presets read from a real unit (`hxfx backup`), opened and built again by the page and by the app. The presets are
/// the person's and Line 6's, so no backup is in the repository: HX_BACKUP says where one is, HX_FIRMWARE which build
/// the unit runs (amps when not said).
@Suite struct RealPresetTests {
    private struct File: Decodable { struct Item: Decodable { let slot: String, name: String, blob: String }; let presets: [Item] }
    private static let env = ProcessInfo.processInfo.environment

    @Test(.enabled(if: env["HX_BACKUP"] != nil)) func opensAndBuildsThemAsThePageDoes() throws {
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: URL(filePath: Self.env["HX_BACKUP"]!)))
        let fw = Firmware(rawValue: Self.env["HX_FIRMWARE"] ?? "amps")!, page = try WebPage(fw), lib = libraries[fw]!
        let irs = String(decoding: try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: irMD5s.map { (String($0), $1) })), as: UTF8.self)
        var built = 0
        for item in file.presets {
            let blob = try PresetBlob([UInt8](hex: item.blob)), read = try Preset.read(blob, name: item.name, lib, likeThePage: true).preset
            let text = String(decoding: try read.fileData(), as: UTF8.self)
            let ours = try page.call("canonFile", text), theirs = try page.call("readHex", item.blob, item.name)
            #expect(ours == theirs, "opening \(item.slot) \(item.name)")
            guard read.problems(lib).isEmpty else { continue }
            let mine = try read.build(on: blob, lib, irMD5s: irMD5s).bytes.hex
            let pages = try page.call("buildHex", text, item.blob, irs)
            #expect(mine == pages, "building \(item.slot) \(item.name)")
            built += 1
        }
        #expect(!file.presets.isEmpty)
        print("real presets: \(file.presets.count) opened, \(built) built")
    }

    /// Nothing is lost on the way: an unchanged preset goes back as it was, and a changed one is only changed there.
    @Test(.enabled(if: env["HX_BACKUP"] != nil)) func keepsWhatNobodyChanged() throws {
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: URL(filePath: Self.env["HX_BACKUP"]!)))
        let lib = libraries[Firmware(rawValue: Self.env["HX_FIRMWARE"] ?? "amps")!]!
        var changed = 0
        for item in file.presets {
            let blob = try PresetBlob([UInt8](hex: item.blob)), o = try Preset.read(blob, name: item.name, lib), other = try PresetBlob(syntheticBase())
            #expect(try o.preset.unitBytes(orOn: other, lib) == blob.withRouting(), "\(item.slot)")
            let filed = try Preset.open(o.preset.fileData()) { libraries[$0]! }.preset
            #expect(filed == o.preset, "\(item.slot) in a file")
            #expect(o.notKept == [], "\(item.slot)")
            guard o.unknownBlocks == 0, o.movedBlocks == 0, o.preset.problems(lib).isEmpty, let at = o.preset.places.first(where: { o.preset[$0] != nil }) else { continue }
            var p = o.preset
            p.toggleBlock(at: at)
            let built = try p.unitBytes(orOn: other, lib, irMD5s: irMD5s), body = try blob.body(), now = try built.body()
            var again = try Preset.read(built, name: item.name, lib).preset
            again.base = p.base
            // 11A has a block this firmware plays as another, with fewer knobs
            if item.slot != "11A" { #expect(again == p, "\(item.slot) changed") }
            for part in [1, 5, 6, 7] { #expect(body[part] == now[part], "\(item.slot) section \(part)") }
            func looks(_ b: MPValue) -> [[MPValue]] { (b[3]?[8]?.array ?? []).map { l in (l.array ?? []).map { e in .array([e[10]!, e[11]![5]!] + (12...16).map { e[$0]! }) } } }
            #expect(looks(body) == looks(now), "\(item.slot) footswitches")
            changed += 1
        }
        print("real presets: \(changed) changed")
    }
}

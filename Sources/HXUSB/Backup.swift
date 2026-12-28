import Foundation

/// A file of presets, in the setup page's own format (web/index.html, saveBackup), so that page can put them back too.
public struct Backup: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var index: Int, slot: String, name: String
        /// The preset's bytes, in hex.
        public var blob: String
        public var missing: [String] = [], changed: [String] = []

        public init(_ entry: PresetEntry, _ bytes: [UInt8]) {
            index = entry.index; slot = entry.slot; name = entry.name
            blob = bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        }
        public var bytes: [UInt8]? {
            let d = blob.utf8.map { Character(Unicode.Scalar($0)).hexDigitValue }
            guard d.count % 2 == 0, !d.contains(nil) else { return nil }
            return stride(from: 0, to: d.count, by: 2).map { UInt8(d[$0]! << 4 | d[$0 + 1]!) }
        }
    }
    static let format = "hx-effects-preset-backup"
    public var format = Self.format, version = 1
    public var made: String, why: String
    public var presets: [Item]

    public init(_ presets: [Item], why: String = "full backup", made: Date = .now) {
        self.presets = presets; self.why = why
        self.made = made.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
    }

    public func fileData() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return try e.encode(self)
    }
    public static func open(_ data: Data) throws -> Backup {
        guard let b = try? JSONDecoder().decode(Backup.self, from: data), b.format == format, b.presets.allSatisfy({ $0.bytes != nil }) else {
            throw USBError.unexpected("That isn't a preset backup.")
        }
        return b
    }
}

extension UnitSession {
    /// Every preset on the unit. `progress` gets how many are done, and of how many.
    public func backup(progress: (Int, Int) -> Void = { _, _ in }) throws -> Backup {
        let list = try presetList()
        var items: [Backup.Item] = []
        for (i, e) in list.enumerated() {
            if let b = try preset(at: e.index) { items.append(.init(e, b)) }
            progress(i + 1, list.count)
        }
        return Backup(items)
    }
}

import AppKit
import HXCore
import SwiftUI

/// Pictures of the models, when the app was built with them (Tools/get_artwork.js).
@MainActor final class Artwork {
    static let shared = Artwork(folder: ProcessInfo.processInfo.environment["HX_ARTWORK"].map { URL(filePath: $0) } ?? Bundle.main.resourceURL?.appending(path: "Artwork"))
    private let folder: URL?
    /// By the firmware's name and the one it shows: hx-effects-nam-lite's effects go by a stock model's name, not by its looks.
    private let files: [String: String]
    private var images: [String: NSImage] = [:]
    /// Line 6's logo, and the HX Effects'.
    private(set) lazy var logo = folder.flatMap { NSImage(contentsOf: $0.appending(path: "logo.png")) }
    private(set) lazy var unitLogo = folder.flatMap { NSImage(contentsOf: $0.appending(path: "hx-effects.png")) }
    /// Line 6's picture of the unit with its screens blank and its rings unlit, and the rings' light (Tools/make_unit_picture.swift).
    private(set) lazy var unitPhoto = folder.flatMap { NSImage(contentsOf: $0.appending(path: "unit.png")) }
    private(set) lazy var unitRings = folder.flatMap { NSImage(contentsOf: $0.appending(path: "unit-rings.png")) }
    /// TONE3000's, as on its page.
    private(set) lazy var toneLogo = folder.flatMap { NSImage(contentsOf: $0.appending(path: "tone3000.svg")) }

    init(folder: URL?) {
        self.folder = folder
        files = folder.flatMap { try? Data(contentsOf: $0.appending(path: "models.json")) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }
    var hasPictures: Bool { !files.isEmpty }
    func image(of m: EffectModel, _ lib: ModelLibrary) -> NSImage? {
        for name in [m.monoName, m.stereoName].compactMap({ $0 }) {
            guard let shown = lib.table[name]?.display, let file = files["\(name)|\(shown)"] else { continue }
            if let i = images[file] { return i }
            guard let folder, let i = NSImage(contentsOf: folder.appending(path: "models").appending(path: file)) else { continue }
            images[file] = i
            return i
        }
        return nil
    }
}

/// A model's picture, or its group's icon.
struct ModelIcon: View {
    @Environment(Editor.self) private var editor
    let model: EffectModel, size: CGFloat
    /// The size of the group's icon, where there is no picture or they're turned off.
    let symbolSize: CGFloat
    var body: some View {
        Group {
            if editor.realPictures, let i = Artwork.shared.image(of: model, editor.lib) { Image(nsImage: i).resizable().interpolation(.high).scaledToFit() }
            else { GroupIcon(group: model.group, size: symbolSize) }
        }
        .frame(width: size, height: size)
    }
}

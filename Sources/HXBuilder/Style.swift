import HXCore
import SwiftUI

extension ModelGroup {
    var color: Color {
        let c: UInt32 = switch self {
        case .distortion: 0xf5901e
        case .dynamics: 0xe3cf2a
        case .eq: 0xb8bec6
        case .modulation: 0x3d94f0
        case .delay: 0x33c27a
        case .reverb: 0xe7739a
        case .pitchSynth: 0xa07bff
        case .filter: 0xcf74e0
        case .wah: 0xc98a4b
        case .amp: 0xff5a4e
        case .preamp: 0xff8a7a
        case .cab: 0xe0a080
        case .ir: 0x8fb57a
        case .volumePan: 0x86aec4
        case .sendReturn: 0xa5a8d6
        case .looper: 0xd9b24c
        }
        return Color(red: Double(c >> 16) / 255, green: Double(c >> 8 & 255) / 255, blue: Double(c & 255) / 255)
    }
    var symbol: String {
        switch self {
        case .distortion: "waveform.path.ecg"
        case .dynamics: "gauge.with.dots.needle.50percent"
        case .eq: "slider.vertical.3"
        case .modulation: "water.waves"
        case .delay: "repeat"
        case .reverb: "dot.radiowaves.left.and.right"
        case .pitchSynth: "music.note"
        case .filter: "line.3.horizontal.decrease"
        case .wah: "mouth"
        case .amp: "amplifier"
        case .preamp: "dial.medium"
        case .cab: "hifispeaker"
        case .ir: "waveform"
        case .volumePan: "speaker.wave.2"
        case .sendReturn: "arrow.left.arrow.right"
        case .looper: "infinity"
        }
    }
}

func percent(_ x: Double) -> String { String(format: "%.1f%%", x) }

/// A block's or a group's icon in its colour.
struct GroupIcon: View {
    let group: ModelGroup, size: CGFloat
    var body: some View {
        Image(systemName: group.symbol).font(.system(size: size, weight: .medium)).foregroundStyle(group.color)
    }
}

extension View {
    func panel() -> some View {
        padding(14).background(.background.secondary, in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)) }
    }
}

/// What is behind the window shows through, as in a sidebar: macOS makes an inspector nearly opaque.
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar; v.blendingMode = .behindWindow; v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_: NSVisualEffectView, context _: Context) {}
}

import HXCore
import SwiftUI

struct Dial: View {
    let fraction: Double, centred: Bool, color: Color
    var body: some View {
        Canvas { g, size in
            let r = min(size.width, size.height) / 2, c = CGPoint(x: size.width / 2, y: size.height / 2)
            // from 7:30 round to 4:30
            func angle(_ f: Double) -> Angle { .degrees(135 + 270 * f) }
            func arc(_ a: Double, _ b: Double) -> Path {
                Path { $0.addArc(center: c, radius: r - 4, startAngle: angle(a), endAngle: angle(b), clockwise: false) }
            }
            let line = StrokeStyle(lineWidth: 5, lineCap: .round)
            g.stroke(arc(0, 1), with: .style(.quaternary), style: line)
            let from = centred ? min(0.5, fraction) : 0, to = centred ? max(0.5, fraction) : fraction
            if to - from > 0.002 { g.stroke(arc(from, to), with: .color(color), style: line) }
            let cap = CGRect(x: c.x - r * 0.6, y: c.y - r * 0.6, width: r * 1.2, height: r * 1.2)
            g.fill(Path(ellipseIn: cap), with: .style(.background))
            g.stroke(Path(ellipseIn: cap), with: .style(.separator))
            let a = angle(fraction).radians
            func at(_ d: Double) -> CGPoint { CGPoint(x: c.x + r * d * cos(a), y: c.y + r * d * sin(a)) }
            g.stroke(Path { $0.move(to: at(0.2)); $0.addLine(to: at(0.5)) }, with: .style(.primary), style: .init(lineWidth: 2.5, lineCap: .round))
        }
    }
}

/// Drag up and down (Shift: fine), arrow keys, double-click for the default. A digit starts typing a value.
struct KnobControl: View {
    let knob: Knob, value: Double, stereo: Bool, color: Color
    let set: (KnobValue) -> Void
    var began: () -> Void = {}, ended: () -> Void = {}, typed: (String) -> Void = { _ in }
    /// Where a drag has got to, before rounding to a whole number.
    @State private var dragged = 0.0
    @FocusState private var focused: Bool

    private var low: Double { knob.min.double }
    private var high: Double { knob.maximum(stereo: stereo).double }
    private var span: Double { high > low ? high - low : 1 }

    var body: some View {
        Dial(fraction: min(1, max(0, (value - low) / span)), centred: knob.isCentred, color: color)
            .frame(width: 58, height: 58)
            .contentShape(.circle)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .overlay { if focused { Circle().strokeBorder(.tint.opacity(0.6), lineWidth: 1).padding(-3) } }
            .overlay {
                KnobMouse(began: { focused = true; dragged = value; began() }, moved: { up, fine in
                    dragged = min(high, max(low, dragged + up / (fine ? 800 : 180) * span))
                    put(dragged)
                }, ended: ended, doubleClicked: { set(knob.defaultValue(stereo: stereo)) })
            }
            .onKeyPress(keys: [.upArrow, .rightArrow, .downArrow, .leftArrow, .home, .end], phases: [.down, .repeat]) { p in
                switch p.key {
                case .home: put(low)
                case .end: put(high)
                default: step(p.key == .upArrow || p.key == .rightArrow ? 1 : -1, fine: p.modifiers.contains(.shift))
                }
                return .handled
            }
            .onKeyPress(characters: .init(charactersIn: "0123456789.,-+"), phases: .down) { p in
                guard p.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
                typed(p.characters)
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel(knob.name)
            .accessibilityValue(knob.text(.number(value)))
            .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1, fine: false) }
            .help("Drag up or down (Shift for fine steps), or type a value. Double-click for the default.")
    }
    private func step(_ n: Double, fine: Bool) { put(value + n * (knob.kind == .whole ? 1 : span / (fine ? 1000 : 100))) }
    private func put(_ v: Double) {
        let v = min(high, max(low, v))
        set(.number(knob.kind == .whole ? (v + 0.5).rounded(.down) : v))
    }
}

/// The mouse on a knob, straight from AppKit: every movement counts, wherever the pointer goes.
private struct KnobMouse: NSViewRepresentable {
    var began: () -> Void, moved: (_ up: Double, _ fine: Bool) -> Void, ended: () -> Void, doubleClicked: () -> Void

    final class Surface: NSView {
        var mouse: KnobMouse?
        private var lastY: CGFloat?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) {
            if e.clickCount == 2 { mouse?.doubleClicked(); return }
            lastY = e.locationInWindow.y
            mouse?.began()
        }
        override func mouseDragged(with e: NSEvent) {
            guard let y = lastY else { return }
            lastY = e.locationInWindow.y
            mouse?.moved(e.locationInWindow.y - y, e.modifierFlags.contains(.shift))
        }
        override func mouseUp(with _: NSEvent) {
            if lastY != nil { lastY = nil; mouse?.ended() }
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ v: Surface, context: Context) { v.mouse = self }
}

/// The IR or the capture a block plays, with room for its whole name.
struct SlotMenu: View {
    let knob: Knob, value: KnobValue, stereo: Bool
    /// What the unit holds; nil when it wasn't read.
    let slots: [IRLibrary.Choice]?
    let set: (KnobValue) -> Void

    private var choices: [IRLibrary.Choice] {
        slots ?? (Int(knob.min.double)...Int(knob.maximum(stereo: stereo).double)).map { .init(id: $0, title: "Slot \($0)") }
    }
    var body: some View {
        Picker(knob.name, selection: Binding { Int(value.double) } set: { set(.number(Double($0))) }) {
            ForEach(choices) { Text(verbatim: $0.title).tag($0.id) }
        }
        .controlSize(.large).fixedSize()
        .help(choices.first { $0.id == Int(value.double) }?.title ?? "")
    }
}

/// A knob, switch or menu with its name and value, whichever suits the parameter.
struct ParameterView: View {
    let knob: Knob, value: KnobValue, stereo: Bool, color: Color
    let set: (KnobValue) -> Void
    var began: () -> Void = {}, ended: () -> Void = {}
    @State private var typing: Typing?

    private var choices: ClosedRange<Int>? {
        guard knob.kind == .whole else { return nil }
        let lo = Int(knob.min.double), hi = Int(knob.maximum(stereo: stereo).double)
        return hi >= lo && (!knob.labels.isEmpty || knob.displayType == "list") && hi - lo < 200 ? lo...hi : nil
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(knob.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(knob.name)
            if knob.kind == .toggle {
                Button { set(.bool(!value.isOn)) } label: { Text(knob.text(value)).frame(minWidth: 54) }
                    .buttonStyle(.bordered).tint(value.isOn ? color : nil).frame(height: 58)
                    .accessibilityLabel(knob.name).accessibilityValue(knob.text(value))
                noValue
            } else if let choices {
                Picker(knob.name, selection: Binding { Int(value.double) } set: { set(.number(Double($0))) }) {
                    ForEach(choices, id: \.self) { Text(knob.text(.number(Double($0)))).tag($0) }
                }
                .labelsHidden().frame(height: 58)
                noValue
            } else {
                KnobControl(knob: knob, value: value.double, stereo: stereo, color: color, set: set, began: began, ended: ended) { typing = Typing(text: $0, isSelected: false) }
                ValueText(knob: knob, value: value, stereo: stereo, typing: $typing, set: set)
            }
        }
        .frame(maxWidth: .infinity)
    }
    /// Keeps what has no value under it in line with the knobs beside it.
    private var noValue: some View { Text(" ").font(.callout).accessibilityHidden(true) }
}

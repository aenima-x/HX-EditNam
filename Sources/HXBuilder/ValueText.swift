import HXCore
import SwiftUI

/// What is being typed in place of a knob's value.
struct Typing: Equatable {
    var text: String
    /// Selected, so that the first key replaces it.
    var isSelected = true
}

/// A knob's value: click it to type another.
struct ValueText: View {
    let knob: Knob, value: KnobValue, stereo: Bool
    @Binding var typing: Typing?
    var font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), alignment = Alignment.center
    let set: (KnobValue) -> Void
    @State private var hovers = false

    var body: some View {
        // always there, so that nothing moves while typing
        Button { typing = Typing(text: knob.text(value)) } label: {
            Text(knob.text(value)).font(Font(font)).lineLimit(1).padding(.horizontal, 5).padding(.vertical, 1)
                .background(.quaternary.opacity(hovers ? 1 : 0), in: .rect(cornerRadius: 4)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { hovers = $0 }.opacity(typing == nil ? 1 : 0)
        .help("Click to type a value").accessibilityLabel("Type a value for \(knob.name)").accessibilityValue(knob.text(value))
        .frame(maxWidth: .infinity, alignment: alignment)
        .overlay {
            if let t = typing {
                ValueField(start: t, font: font, alignment: alignment == .trailing ? .right : .center, name: knob.name, ended: end)
                    .padding(.horizontal, 4).background(.background, in: .rect(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.tint) }
                    .frame(maxWidth: 84)
            }
        }
        // turned on the unit, or another snapshot
        .onChange(of: value) { typing = nil }
    }
    private func end(_ text: String?) {
        typing = nil
        // as it was: the value itself may have more decimals than it shows
        guard let text, !text.allSatisfy(\.isWhitespace), text != knob.text(value) else { return }
        if let v = knob.value(typed: text, now: value, stereo: stereo) { set(v) } else { NSSound.beep() }
    }
}

/// Return, Tab, a click elsewhere or a command (as Save) keep what was typed; Esc doesn't.
private struct ValueField: NSViewRepresentable {
    let start: Typing, font: NSFont, alignment: NSTextAlignment, name: String
    let ended: (String?) -> Void

    final class Field: NSTextField, NSTextFieldDelegate {
        var start = Typing(text: ""), ended: ((String?) -> Void)?
        private var clicks: Any?, commands: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            guard window != nil else { return stopWatching() }
            DispatchQueue.main.async { [weak self] in self?.begin() }
        }
        private func begin() {
            guard let window, clicks == nil else { return }
            window.makeFirstResponder(self)
            if !start.isSelected { currentEditor()?.selectedRange = NSRange(location: stringValue.utf16.count, length: 0) }
            // most of the window doesn't take the focus when clicked, so the field wouldn't know
            clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                if let self, e.window !== self.window || !self.bounds.contains(self.convert(e.locationInWindow, from: nil)) { self.end(keeping: true) }
                return e
            }
            // before the command itself, which may save the preset
            commands = NotificationCenter.default.addObserver(forName: NSMenu.willSendActionNotification, object: nil, queue: nil) { [weak self] n in
                nonisolated(unsafe) let item = n.userInfo?["MenuItem"] as? NSMenuItem     // menus work on the main thread
                MainActor.assumeIsolated {
                    let action = item?.action.map(NSStringFromSelector)
                    if !["cut:", "copy:", "paste:", "selectAll:", "undo:", "redo:", "delete:"].contains(action) { self?.end(keeping: true) }
                }
            }
        }
        private func stopWatching() {
            if let clicks { NSEvent.removeMonitor(clicks) }
            if let commands { NotificationCenter.default.removeObserver(commands) }
            clicks = nil; commands = nil
        }
        func end(keeping: Bool) {
            stopWatching()
            let e = ended
            ended = nil                                         // once
            e?(keeping ? stringValue : nil)
        }
        func control(_: NSControl, textView _: NSTextView, doCommandBy s: Selector) -> Bool {
            switch s {
            case #selector(insertNewline), #selector(insertTab), #selector(insertBacktab): end(keeping: true)
            case #selector(cancelOperation): end(keeping: false)
            default: return false
            }
            return true
        }
        /// Neither a click nor a key: the field is going away, as the value changed meanwhile.
        func controlTextDidEndEditing(_: Notification) { end(keeping: false) }
    }

    func makeNSView(context: Context) -> Field {
        let f = Field()
        f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none
        f.usesSingleLineMode = true; f.cell?.isScrollable = true
        f.font = font; f.alignment = alignment; f.stringValue = start.text
        f.setAccessibilityLabel(name)
        f.start = start; f.ended = ended; f.delegate = f
        return f
    }
    func updateNSView(_: Field, context: Context) {}
}

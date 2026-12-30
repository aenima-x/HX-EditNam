import Foundation

extension Double {
    /// JavaScript's toFixed, so values read the same as on the web page: halves round away from zero, which
    /// `String(format:)` doesn't do.
    func fixed(_ digits: Int) -> String {
        guard isFinite else { return "\(self)" }
        // the number's exact decimal digits, cut (not rounded) after the wanted ones
        let s = String(format: "%.60f", abs(self)), dot = s.firstIndex(of: ".")!
        var d = Array((s[..<dot] + s[s.index(after: dot)...]).utf8)
        let keep = s.distance(from: s.startIndex, to: dot) + digits, up = d[keep] >= 53
        d.removeSubrange(keep...)
        if up {
            var i = d.count - 1
            while i >= 0, d[i] == 57 { d[i] = 48; i -= 1 }
            if i >= 0 { d[i] += 1 } else { d.insert(49, at: 0) }
        }
        var out = String(decoding: d, as: UTF8.self)
        if digits > 0 { out.insert(".", at: out.index(out.endIndex, offsetBy: -digits)) }
        return (self < 0 ? "-" : "") + out
    }
}

extension Knob {
    /// Some go from -100% to 100%, or up to 200%.
    private var percentSize: Double { max.double <= 2.0001 ? 100 : 1 }

    /// A value as the unit shows it.
    public func text(_ value: KnobValue) -> String {
        if kind == .toggle { return labels[value.isOn ? 1 : 0] ?? (value.isOn ? "On" : "Off") }
        let v = value.double, lo = min.double, hi = max.double, whole = Int((v + 0.5).rounded(.down))
        if let l = labels[whole] { return l }
        if let s = minString, v <= lo { return s }
        if let s = maxString, v >= hi { return s }
        if let s = midString, abs(v - (lo + hi) / 2) < (hi - lo) / 400 { return s }
        let unit = lo == 0 && hi <= 1.0001, sign = v > 0 ? "+" : ""
        func side(_ a: String, _ b: String) -> String {
            let c = (v - 0.5) * 200
            return abs(c) < 0.5 ? "Center" : c < 0 ? "\(a) \((-c).fixed(0))" : "\(b) \(c.fixed(0))"
        }
        switch displayType {
        case "knob": return (unit ? v * 10 : v).fixed(1)
        case "percent": return (percentSize * v).fixed(0) + "%"
        case "db", "volume": return "\(sign)\(v.fixed(1)) dB"
        case "hz": return v >= 1000 ? "\((v / 1000).fixed(v >= 10000 ? 1 : 2)) kHz" : "\(v.fixed(v < 100 ? 1 : 0)) Hz"
        case "time", "rt60": return v < 1 ? "\((v * 1000).fixed(0)) ms" : "\(v.fixed(v < 10 ? 2 : 1)) s"
        case "timeAB": return "\(sign)\((v * 1000).fixed(1)) ms"
        case "pan", "blend": return side("Left", "Right")
        case "abpan": return side("A", "B")
        case "inches": return "\(v.fixed(1)) in"
        case "micAngle": return "\(v.fixed(0))°"
        case "micPosition": return (v * 10).fixed(1)
        case "tenths": return v.fixed(1)
        case "ratio": return "\(v.fixed(1)):1"
        case "stepsAndCents": return "\(sign)\(v.fixed(1))"
        default: return kind == .whole ? String(whole) : unit ? (v * 10).fixed(1) : v.fixed(2)
        }
    }
}

// MARK: Typed

extension Knob {
    /// What someone typed for this knob: a number as the unit shows it, with or without its unit, or one of the words it shows
    /// ("Center", "Off"). A bare number is in the unit `now` shows, or in the other one if only that is possible: 800 at
    /// 5.00 kHz is 800 Hz. Past either end is the end. Nil if it can't be told.
    public func value(typed text: String, now: KnobValue, stereo: Bool) -> KnobValue? {
        guard kind != .toggle else { return nil }
        let s = text.lowercased().replacing(",", with: ".").replacing("−", with: "-").filter { !$0.isWhitespace }
        func isTyped(_ shown: String?) -> Bool { shown.map { $0.lowercased().filter { !$0.isWhitespace } == s } ?? false }
        let lo = min.double, hi = maximum(stereo: stereo).double
        func at(_ v: Double) -> KnobValue {
            let v = Swift.min(hi, Swift.max(lo, v))
            return .number(kind == .whole ? (v + 0.5).rounded(.down) : v)
        }
        if let l = labels.first(where: { isTyped($0.value) }) { return at(Double(l.key)) }
        if isTyped(minString) { return at(lo) }
        if isTyped(maxString) { return at(hi) }
        if isTyped(midString) { return at((lo + max.double) / 2) }
        if isCentred { return side(s, now: now.double).map { at(0.5 + $0 / 200) } }

        guard let m = s.wholeMatch(of: /([+-]?(?:\d+\.?\d*|\.\d+))(.*)/), let n = Double(m.1.hasPrefix("+") ? m.1.dropFirst() : m.1) else { return nil }
        let units = typedUnits(now: now.double)
        if !m.2.isEmpty { return units.first { $0.names.contains(String(m.2)) }.map { at(n * $0.size) } }
        // some leeway, as an end shows rounded
        let fits = units.first { (lo - abs(lo) * 0.05...hi + abs(hi) * 0.05).contains(n * $0.size) }
        return at(n * (fits ?? units[0]).size)
    }

    /// From -100 to 100. A bare number stays on the side the knob is on.
    private func side(_ s: String, now: Double) -> Double? {
        if ["center", "centre", "c"].contains(s) { return 0 }
        let sides = displayType == "abpan" ? [("a", -1.0), ("b", 1)] : [("left", -1), ("right", 1), ("l", -1), ("r", 1)]
        for (name, sign) in sides {
            let rest = s.hasPrefix(name) ? s.dropFirst(name.count) : s.hasSuffix(name) ? s.dropLast(name.count) : nil
            if let rest { return rest.allSatisfy { $0.isNumber || $0 == "." } ? Double(rest).map { $0 * sign } : nil }
        }
        guard s.wholeMatch(of: /[+-]?(\d+\.?\d*|\.\d+)%?/) != nil, let n = Double(s.filter { $0 != "%" && $0 != "+" }) else { return nil }
        return s.hasPrefix("+") || s.hasPrefix("-") || now >= 0.4975 ? n : -n
    }

    /// The units `text` shows this knob in, the one it shows `now` first.
    private func typedUnits(now: Double) -> [(names: [String], size: Double)] {
        let unit = min.double == 0 && max.double <= 1.0001
        switch displayType {
        case "knob": return [([], unit ? 0.1 : 1)]
        case "percent": return [(["%"], 1 / percentSize)]
        case "db", "volume": return [(["db"], 1)]
        case "hz":
            let units: [(names: [String], size: Double)] = [(["hz"], 1), (["khz", "k"], 1000)]
            return now >= 1000 ? units.reversed() : units
        case "time", "rt60":
            let units: [(names: [String], size: Double)] = [(["ms"], 0.001), (["s", "sec"], 1)]
            return now >= 1 ? units.reversed() : units
        case "timeAB": return [(["ms"], 0.001)]
        case "inches": return [(["in", "\"", "”"], 1)]
        case "micAngle": return [(["°"], 1)]
        case "micPosition": return [([], 0.1)]
        case "ratio": return [([":1"], 1)]
        case "tenths", "stepsAndCents": return [([], 1)]
        default: return [([], kind != .whole && unit ? 0.1 : 1)]
        }
    }
}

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
        case "percent": return (unit ? v * 100 : v).fixed(0) + "%"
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

import Foundation

/// A NAM A2 Lite capture (.nam) as the samples of a User IR, which is how NAM A2 Lite gets it on the unit: the same samples
/// as the setup page's web/nam2ir-core.js, level-matched as it does.
///
/// 2,048 samples: a header (0.5, -0.5, 3, a scale 2^e, 1871 / 1024, the input level, 0, 0), the capture's 1,871 weights in
/// the order the kernel loads them, their state in silence (72), all divided by 2^e, then zeros.
public struct NAMCapture: Sendable {
    public let name: String
    /// Said to the person: it was trained at another rate.
    public let warning: String?
    private let weights: [Double], inputLevel: Double?

    private static let c = 3, headTaps = 16, count = 1871, sampleCount = 2048, limit = 15.8489
    private static let kernel = Array(repeating: 6, count: 14) + [15, 15] + Array(repeating: 6, count: 7)
    private static let dilation = [1, 3, 7, 17, 41, 101, 239, 1, 3, 7, 17, 41, 101, 239, 1, 13, 1, 3, 7, 17, 41, 101, 239]
    /// The input at 0 dBFS of the Stomp, not measured on the HX Effects.
    private static let unitLevel = 11.5
    static let target = -18.0

    /// Whether an IR slot's samples are a capture, by their header.
    public static func isOne(_ samples: [UInt8]) -> Bool {
        samples.count == sampleCount * 4 && Array(samples[0..<12]) == [0.5, -0.5, Float(c)].flatMap { x in withUnsafeBytes(of: x.bitPattern.littleEndian) { Array($0) } }
    }

    public init(file: Data) throws {
        guard let d = try? JSONDecoder().decode(JSON.self, from: file), let kind = d["architecture"]?.text else { throw PresetError("This isn't a NAM capture.") }
        func list(_ j: JSON?) -> [JSON] { if case .array(let a)? = j { a } else { [] } }
        let models = kind == "SlimmableContainer" ? list(d["config"]?["submodels"]).compactMap { $0["model"] } : [d]
        guard let m = models.first(where: { $0["architecture"]?.text == "WaveNet" && list($0["config"]?["layers"]).first?["channels"]?.int == Self.c }) else {
            throw PresetError("There's no A2 Lite capture in it, the only kind the HX Effects plays.")
        }
        let layers = list(m["config"]?["layers"]), l = layers[0]
        func ints(_ j: JSON?) -> [Int]? { if case .array(let a)? = j { a.map { $0.int ?? -1 } } else { nil } }
        let w = list(m["weights"]).compactMap(\.double)
        guard layers.count == 1, ints(l["kernel_sizes"]) ?? Self.kernel == Self.kernel, ints(l["dilations"]) ?? Self.dilation == Self.dilation,
              list(l["activation"]).allSatisfy({ $0 == .null || ($0["type"]?.text == "LeakyReLU" && $0["negative_slope"]?.double == 0.01) }),
              list(l["gating_mode"]).allSatisfy({ $0 == .null || $0 == .string("none") }), w.count == Self.count, w.allSatisfy(\.isFinite) else {
            throw PresetError("It isn't an A2 Lite capture the HX Effects can run.")
        }
        weights = w
        name = d["metadata"]?["name"]?.text ?? ""
        inputLevel = d["metadata"]?["input_level_dbu"].flatMap { if case .number(let n) = $0, n.isFinite { n } else { nil } }
        let rate = m["sample_rate"]?.double ?? d["sample_rate"]?.double ?? 48000
        warning = rate == 48000 ? nil : "It was trained at \(rate.fixed(0)) Hz and the HX Effects runs at 48000, so it will sound off."
    }

    /// Little-endian 32-bit floats, as a slot holds them. `matched`: brought to the level the others have.
    public func samples(matched: Bool = true) throws -> [UInt8] {
        var w = weights
        if matched { w[w.count - 1] *= pow(10, (Self.target - loudness()) / 20) }       // the head's scale: only the level
        let s = try stream(w), peak = s.reduce(0) { max($0, abs($1)) }
        var e = 0
        while peak / pow(2, Double(e)) > 15.5 { e += 1; if e > 64 { throw PresetError("The capture's weights make no sense.") } }
        let scale = pow(2, Double(e))
        var v = [0.5, -0.5, Double(Self.c), scale, Double(Self.count) / 1024, try levelWord(), 0, 0] + s.map { $0 / scale }
        guard v.allSatisfy({ abs($0) < Self.limit }) else { throw PresetError("The capture has weights the unit can't take.") }
        v += Array(repeating: 0, count: Self.sampleCount - v.count)
        return v.flatMap { x in withUnsafeBytes(of: Float(x).bitPattern.littleEndian) { Array($0) } }
    }

    private func levelWord() throws -> Double {
        guard let inputLevel else { return 0 }
        let g = Double(Float(pow(10, -inputLevel / 20)))
        guard g > 0, g < Self.limit else { throw PresetError("The capture's input level (\(inputLevel.fixed(1)) dBu) is out of range.") }
        return g
    }

    // MARK: Level

    /// How loud it plays a strummed E-A-D chord at -10 dBFS: K-weighted (BS.1770), in dB.
    func loudness() -> Double {
        let trim = Double(Float(((try? levelWord()) ?? 0) * Double(Float(pow(10, Self.unitLevel / 20)))))
        let gain = trim > 0 ? trim : 1
        let y = play(Self.chord.map { $0 * gain })
        let k = Self.biquad(Self.biquad(y, [1.53512485958697, -2.69169618940638, 1.19839281085285], [1, -1.69065929318241, 0.73248077421585]),
                            [1, -2, 1], [1, -1.99004745483398, 0.99007225036621])
        return 10 * log10(k.reduce(0) { $0 + $1 * $1 } / Double(k.count) + 1e-20)
    }
    private static let rate = 48000, padding = 8192
    private static let chord: [Double] = {
        var out = [Double](repeating: 0, count: rate)
        for (k, f) in [82.41, 110, 146.83].enumerated() {
            let start = Int((Double(k) * 0.015 * Double(rate)).rounded(.down))
            for i in 0..<rate - start {
                let t = Double(i) / Double(rate)
                var tone = 0.0
                for h in 0..<6 { tone += pow(0.6, Double(h)) * sin(2 * Double.pi * f * Double(h + 1) * t) }
                out[start + i] += exp(-3 * t) * tone
            }
        }
        let g = pow(10, -10.0 / 20) / out.reduce(0) { max($0, abs($1)) }
        return out.map { $0 * g }
    }()
    private static func biquad(_ x: [Double], _ b: [Double], _ a: [Double]) -> [Double] {
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        return x.map { v in
            let r = b[0] * v + b[1] * x1 + b[2] * x2 - a[1] * y1 - a[2] * y2
            x2 = x1; x1 = v; y2 = y1; y1 = r
            return r
        }
    }
    /// The capture's own network, run on a signal.
    private func play(_ signal: [Double]) -> [Double] {
        let c = Self.c, n = Self.padding + signal.count, pad = Self.padding
        func buffer() -> UnsafeMutablePointer<Double> { let p = UnsafeMutablePointer<Double>.allocate(capacity: n); p.initialize(repeating: 0, count: n); return p }
        let u = buffer(), z = (0..<c).map { _ in buffer() }, x = (0..<c).map { _ in buffer() }, sum = (0..<c).map { _ in buffer() }
        defer { for p in [u] + z + x + sum { p.deallocate() } }
        for i in signal.indices { u[pad + i] = signal[i] }
        return weights.withUnsafeBufferPointer { w in
            for k in 0..<c { let g = w[k], xk = x[k]; for i in 0..<n { xk[i] = g * u[i] } }
            var o = c
            for (k, d) in zip(Self.kernel, Self.dilation) {
                let conv = o, bias = conv + c * c * k, mix = bias + c, out = mix + c, outBias = out + c * c
                o = outBias + c
                for a in 0..<c {
                    let za = z[a], b0 = w[bias + a], m0 = w[mix + a]
                    for i in 0..<n { za[i] = b0 + m0 * u[i] }
                    for t in 0..<k {
                        let s = (k - 1 - t) * d
                        for j in 0..<c {
                            let g = w[conv + (a * c + j) * k + t], xj = x[j]
                            for i in s..<n { za[i] += g * xj[i - s] }
                        }
                    }
                    let h = sum[a]
                    for i in 0..<n { let v = za[i], y = v > 0 ? v : 0.01 * v; za[i] = y; h[i] += y }
                }
                for a in 0..<c {
                    let xa = x[a], b1 = w[outBias + a], g0 = w[out + a * c], g1 = w[out + a * c + 1], g2 = w[out + a * c + 2], z0 = z[0], z1 = z[1], z2 = z[2]
                    for i in 0..<n { xa[i] += b1 + g0 * z0[i] + g1 * z1[i] + g2 * z2[i] }
                }
            }
            let head = o, bias = w[o + c * Self.headTaps], scale = w[o + c * Self.headTaps + 1]
            return (pad..<n).map { i in
                var acc = 0.0
                for t in 0..<Self.headTaps { for a in 0..<c { acc += w[head + a * Self.headTaps + t] * sum[a][i - (Self.headTaps - 1 - t)] } }
                return scale * (acc + bias)
            }
        }
    }

    // MARK: The kernel's order

    private struct Layers { var blocks: [[Double]], head: [Double], input: [Double], scale: Double }
    private static func layers(_ w: [Double]) -> Layers {
        var o = c, blocks: [[Double]] = []
        for k in kernel {
            let conv = o, bias = conv + c * c * k, mix = bias + c, out = mix + c, outBias = out + c * c
            o = outBias + c
            var b: [Double] = []
            for i in 0..<c { b += [w[bias + i], w[mix + i]] }
            for t in 0..<k { for j in 0..<c { for i in 0..<c { b.append(w[conv + (i * c + j) * k + t]) } } }
            for i in 0..<c {
                b.append(w[outBias + i])
                for j in 0..<c { b.append(w[out + i * c + j]) }
            }
            blocks.append(b)
        }
        var head = [w[o + c * headTaps]]
        for t in 0..<headTaps { for j in 0..<c { head.append(w[o + j * headTaps + t]) } }
        return Layers(blocks: blocks, head: head, input: Array(w[0..<c]), scale: w[o + c * headTaps + 1])
    }
    /// What the kernel's memory holds after silence, in its own 32-bit steps: a change of capture fills it with this, so it
    /// doesn't pop.
    private static func silence(_ w: [Double]) -> [Double] {
        let l = layers(w)
        var x = l.input.map { Float($0) * 0 }, sum = [Float](repeating: 0, count: c), states: [Float] = []
        for (n, k) in kernel.enumerated() {
            let b = l.blocks[n].map { Float($0) }
            states += x
            let a = (0..<c).map { i -> Float in
                var v = (b[2 * i] + b[2 * i + 1] * 0) + 0
                for t in 0..<k { for j in 0..<c { v += b[2 * c + (t * c + j) * c + i] * x[j] } }
                return max(v, v * 0.01)
            }
            for i in 0..<c { sum[i] += a[i] }
            let o = 2 * c + k * c * c
            for i in 0..<c {
                var u = b[o + 4 * i]
                for j in 0..<c { u += a[j] * b[o + 4 * i + 1 + j] }
                x[i] += u
            }
        }
        return (sum + states).map(Double.init)
    }
    private func stream(_ w: [Double]) throws -> [Double] {
        let l = Self.layers(w)
        return l.input + l.head + [l.scale] + l.blocks.joined() + Self.silence(w).map { $0 / 16 }
    }
}

/// A 48 kHz mono 32-bit float .wav, as the setup page writes and takes them.
public func irWave(_ samples: [UInt8]) -> Data {
    func le32(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
    func le16(_ n: Int) -> [UInt8] { Array(le32(n)[0..<2]) }
    var b = Array("RIFF".utf8) + le32(36 + samples.count) + Array("WAVEfmt ".utf8) + le32(16)
    b += le16(3) + le16(1) + le32(48000) + le32(48000 * 4) + le16(4) + le16(32)
    b += Array("data".utf8) + le32(samples.count) + samples
    return Data(b)
}

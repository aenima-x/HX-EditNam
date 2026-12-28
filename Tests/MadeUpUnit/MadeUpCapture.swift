import Foundation

/// A made-up A2 Lite capture, no one's: weights from a seed.
func madeUpCapture(seed: UInt64, dbu: Double? = 12.5, rate: Int = 48000, slimmable: Bool = false) -> Data {
    var x = seed &* 0x9E3779B97F4A7C15 | 1
    let w = (0..<1871).map { i -> Double in
        x ^= x << 13; x ^= x >> 7; x ^= x << 17
        let v = Double(Int64(x % 2001)) / 1000 - 1
        return i == 1870 ? 0.02 : v * (i % 97 == 0 ? 1.2 : 0.25)
    }
    let kernel = Array(repeating: 6, count: 14) + [15, 15] + Array(repeating: 6, count: 7)
    let dilation = [1, 3, 7, 17, 41, 101, 239, 1, 3, 7, 17, 41, 101, 239, 1, 13, 1, 3, 7, 17, 41, 101, 239]
    let layer: [String: Any] = ["input_size": 1, "condition_size": 1, "channels": 3, "head_size": 1, "kernel_sizes": kernel, "dilations": dilation,
                                "activation": kernel.map { _ in ["type": "LeakyReLU", "negative_slope": 0.01] as [String: Any] }]
    var meta: [String: Any] = ["name": "Made up"]
    meta["input_level_dbu"] = dbu
    var m: [String: Any] = ["version": "0.7.0", "architecture": "WaveNet", "config": ["layers": [layer], "head_scale": 0.02], "weights": w, "sample_rate": rate, "metadata": meta]
    if slimmable { m = ["version": "0.7.0", "architecture": "SlimmableContainer", "config": ["submodels": [["max_value": 1, "model": m]]], "metadata": meta, "sample_rate": rate] }
    return try! JSONSerialization.data(withJSONObject: m)
}

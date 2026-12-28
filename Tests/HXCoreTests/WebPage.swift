import Foundation
@testable import HXCore

/// The web preset builder's own code (index.html and preset-core.js, as they are in the hx-effects-nam-lite folder), running in Node
/// without a browser: what the Swift code is compared with. (JavaScriptCore would do, but it has no JIT inside a test
/// process, and the page's code then takes minutes.)
final class WebPage {
    private let process = Process(), input = Pipe(), output = Pipe()
    private var pending = Data()

    static let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "hx-effects-nam-lite")

    init(_ firmware: Firmware, realNames: Bool = true, lowerCharges: Bool = true) throws {
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["node", "-e", Self.server]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"    // Xcode's is short
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        try process.run()

        try run(Self.browser)
        let dir = Self.repo.appending(path: "tools/preset-builder")
        for f in ["preset-core.js", "fw-catalog.js", "real-names.js", "fair-costs.js"] {
            try run(String(contentsOf: dir.appending(path: f), encoding: .utf8))
        }
        let html = try String(contentsOf: dir.appending(path: "index.html"), encoding: .utf8)
        guard let a = html.range(of: "<script>\n"), let b = html.range(of: "</script>", range: a.upperBound..<html.endIndex) else {
            throw PresetError("index.html: no script")
        }
        try run(String(html[a.upperBound..<b.lowerBound]))
        try run(Self.helpers)
        try run("ui.realNames = \(realNames); ui.fairCosts = \(lowerCharges); setCatalog(expandCatalog(FW_CATALOG)); state.build = '\(firmware.rawValue)'; setModels(state.build);")
    }
    deinit {
        try? input.fileHandleForWriting.close()                 // Node ends with its input
    }

    /// Runs a script in the page; its last value as text, nil for null.
    @discardableResult
    func run(_ code: String) throws -> String? { try ask(["code": code]) }
    /// Calls a function of the page.
    func call(_ function: String, _ args: Any...) throws -> String { try ask(["code": function, "args": args]) ?? "null" }

    private func ask(_ request: [String: Any]) throws -> String? {
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: request) + [10])
        while true {
            if let end = pending.firstIndex(of: 10) {
                let answer = try JSONSerialization.jsonObject(with: pending[pending.startIndex..<end]) as? [String: Any]
                pending = Data(pending[pending.index(after: end)...])
                if let e = answer?["error"] as? String { throw PresetError("JavaScript: \(e)") }
                return answer?["value"] as? String
            }
            let more = output.fileHandleForReading.availableData
            guard !more.isEmpty else { throw PresetError("Node stopped (is it installed?)") }
            pending += more
        }
    }

    /// One request a line: {code, args?} -> {value} or {error}.
    private static let server = """
    const vm = require("vm");
    require("readline").createInterface({ input: process.stdin }).on("line", line => {
      const { code, args } = JSON.parse(line);
      let out;
      try {
        let v = vm.runInThisContext(code);
        if (args) v = v(...args);
        out = { value: v == null ? null : String(v) };
      } catch (e) { out = { error: String(e && e.stack || e) }; }
      process.stdout.write(JSON.stringify(out) + "\\n");
    });
    """

    private static let browser = """
    {
      const stub = new Proxy(function () {}, { get: (t, k) => k === Symbol.toPrimitive ? () => "" : stub, set: () => true, apply: () => stub, construct: () => stub });
      const put = (k, value) => Object.defineProperty(globalThis, k, { value, writable: true, configurable: true });
      put("window", globalThis); put("self", globalThis); put("document", stub); put("indexedDB", stub); put("navigator", {});
      put("location", { pathname: "/tools/preset-builder/" });
      put("localStorage", { getItem: () => null, setItem: () => {}, removeItem: () => {} });
      put("setTimeout", () => 0); put("clearTimeout", () => {}); put("addEventListener", () => {}); put("confirm", () => true);
    }
    """

    private static let helpers = """
    var said = null;
    render = () => {}; save = () => {}; toast = m => { said = m; };
    var hex = b => Array.from(b, x => x.toString(16).padStart(2, "0")).join("");
    var unhex = s => Uint8Array.from(s.match(/../g) || [], x => parseInt(x, 16));
    // the state with everything optional written out, keys sorted, so equal presets give equal text
    var sorted = o => Array.isArray(o) ? o.map(sorted) : o && typeof o === "object" ? Object.fromEntries(Object.keys(o).sort().filter(k => o[k] !== undefined).map(k => [k, sorted(o[k])])) : o;
    var canon = s => JSON.stringify(sorted({ name: s.name, build: s.build, split: s.split, merge: s.merge, snaps: s.snaps, cmds: s.cmds,
      sv: s.splitBlock.values, mv: s.mergeBlock.values,
      rows: s.rows.map(r => r.map(b => b && { model: b.model, stereo: !!b.stereo, values: b.values, bypass: b.snapBypass !== false,
        snap: b.snapBypass === false ? Array(4).fill(!!b.enabled) : snapOf(b), on: !!b.enabled, fs: b.fs || 0, cc: b.midiCC ?? null,
        ctl: Object.fromEntries(Object.entries(b.ctl || {}).map(([k, c]) => [k, { ...c, cc: c.src === "midi" ? c.cc : undefined }])) })) }));
    // controllers in the knobs' order, as the app numbers them (the page: in the order they were added)
    var orderCtl = () => state.rows.flat().forEach(b => { if (b && b.ctl) b.ctl = Object.fromEntries(byId[b.model].params.filter(p => b.ctl[p.symbolicID]).map(p => [p.symbolicID, b.ctl[p.symbolicID]])); });
    var adopt = text => { if (!adoptState(JSON.parse(text).state)) throw new Error("adoptState refused it"); };
    var buildHex = (text, base, irs) => { adopt(text); orderCtl(); const r = buildSpec(); if (r.problems.length) return "problem: " + r.problems[0];
      return hex(PRESET.build(unhex(base), r.spec, fwTable(), JSON.parse(irs))); };
    var readHex = (blob, name) => { emptyEditor(); const r = loadFromBlob(unhex(blob)); state.name = name; return canon(state); };
    var canonFile = text => canon(JSON.parse(text).state);
    """
}

extension [UInt8] {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    init(hex: String) {
        let d = Array<UInt8>(hex.utf8).map { $0 < 58 ? $0 - 48 : $0 - 87 }
        self = stride(from: 0, to: d.count, by: 2).map { d[$0] << 4 | d[$0 + 1] }
    }
}

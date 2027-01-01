import AppKit
import CryptoKit
import Foundation
import HXCore
import HXUSB
import Observation
import Security

/// TONE3000 (https://www.tone3000.com/api): sign-in in its own page, the person's tones, and their captures. Nothing is
/// kept on the Mac but the sign-in, in the Keychain.
@MainActor final class ToneService {
    struct Failure: LocalizedError, Equatable { let errorDescription: String?; init(_ s: String) { errorDescription = s } }
    struct Tokens: Codable, Equatable { var access: String, refresh: String?, until: Date }
    /// Where the sign-in is kept.
    struct Store { var load: @MainActor () -> Data?, save: @MainActor (Data?) -> Void }

    static let api = URL(string: "https://www.tone3000.com/api/v1")!, scheme = "hx-preset-builder", redirect = "hx-preset-builder://callback"
    private let store: Store
    private let fetch: (URLRequest) async throws -> (Data, URLResponse)
    private let browse: @MainActor (URL) async throws -> URL
    private let key: () -> String
    private var tokens: Tokens?
    private var refreshing: Task<Void, Error>?

    init(key: @escaping () -> String, store: Store = .keychain, fetch: @escaping (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) },
         browse: @escaping @MainActor (URL) async throws -> URL) {
        self.key = key; self.store = store; self.fetch = fetch; self.browse = browse
        tokens = store.load().flatMap { try? JSONDecoder().decode(Tokens.self, from: $0) }
    }
    var isSignedIn: Bool { tokens != nil }
    func signOut() { keep(nil) }
    private func keep(_ t: Tokens?) {
        tokens = t
        store.save(t.flatMap { try? JSONEncoder().encode($0) })
    }

    /// TONE3000's Select page: sign-in, its tone browser, and back with the tone picked. nil: none was.
    func select() async throws -> Int? {
        guard !key().isEmpty else { throw Failure("TONE3000 needs a key first.") }
        let verifier = Self.random(32), state = Self.random(16)
        var c = URLComponents(url: Self.api.appending(path: "oauth/authorize"), resolvingAgainstBaseURL: false)!
        c.queryItems = [("client_id", key()), ("redirect_uri", Self.redirect), ("response_type", "code"), ("state", state), ("code_challenge_method", "S256"),
                        ("code_challenge", Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))), ("prompt", "select_tone"), ("format", "nam"),
                        ("architecture", "2"), ("preview", "true")].map { URLQueryItem(name: $0.0, value: $0.1) }
        let back = try await browse(c.url!)
        let q = Dictionary((URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard q["state"] == state else { throw Failure("TONE3000's answer didn't match this sign-in. Try again.") }
        if let e = q["error"] { throw Failure("TONE3000: \(q["error_description"] ?? e)") }
        if let code = q["code"] { try await token(["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": Self.redirect]) }
        return q["tone_id"].flatMap { Int($0) }
    }
    private func token(_ fields: [String: String]) async throws {
        struct Answer: Decodable { var access_token: String?, refresh_token: String?, expires_in: Double?, error: String?, error_description: String? }
        var r = URLRequest(url: Self.api.appending(path: "oauth/token"))
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        r.httpBody = Data(fields.merging(["client_id": key()]) { a, _ in a }.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain)!)" }.joined(separator: "&").utf8)
        let (d, response) = try await fetch(r), status = (response as? HTTPURLResponse)?.statusCode ?? 0, a = try? JSONDecoder().decode(Answer.self, from: d)
        guard status == 200, let access = a?.access_token else {
            if fields["refresh_token"] != nil, [400, 401].contains(status) { keep(nil); throw Self.signedOut }     // not for a passing trouble
            throw Failure("TONE3000's sign-in failed: \(a?.error_description ?? a?.error ?? "\(status)").")
        }
        keep(Tokens(access: access, refresh: a?.refresh_token ?? fields["refresh_token"], until: .now + (a?.expires_in ?? 3600) - 60))
    }

    static let signedOut = Failure("You're signed out of TONE3000. Sign in again.")
    /// The sign-in goes to TONE3000 alone, whatever address its answers give.
    func get(_ url: URL) async throws -> Data { try await ask(url, "GET") }
    private func ask(_ url: URL, _ method: String) async throws -> Data {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { throw Failure("TONE3000 gave an address that can't be used.") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        if host == "tone3000.com" || host.hasSuffix(".tone3000.com") {
            if let t = tokens, t.until < .now { try await refresh(t) }
            guard let t = tokens else { throw Self.signedOut }
            r.setValue("Bearer \(t.access)", forHTTPHeaderField: "Authorization")
        }
        let (d, response) = try await fetch(r)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return d
        case 401: keep(nil); throw Self.signedOut
        case 403 where method != "GET": throw Failure("TONE3000 doesn't let the app change that. Sign out and sign in again, or do it in its page.")
        case 429: throw Failure("TONE3000 asks to slow down. Wait a minute and try again.")
        case let n: throw Failure("TONE3000 answered with an error (\(n)).")
        }
    }
    private func refresh(_ t: Tokens) async throws {
        guard let old = t.refresh else { keep(nil); throw Self.signedOut }
        // one for all the requests waiting for it
        let task = refreshing ?? Task { try await token(["grant_type": "refresh_token", "refresh_token": old]) }
        refreshing = task
        defer { refreshing = nil }
        try await task.value
    }
    func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        var c = URLComponents(url: Self.api.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        let d = try await get(c.url!)
        do { return try JSONDecoder().decode(T.self, from: d) } catch { throw Failure("TONE3000's answer can't be read.") }
    }

    /// Adds a tone to the person's favorites, or takes it out. Either is fine if it was so already.
    func setFavorite(_ on: Bool, _ tone: Int) async throws { _ = try await ask(Self.api.appending(path: "tones/\(tone)/favorite"), on ? "PUT" : "DELETE") }

    private static func random(_ n: Int) -> String { base64URL(SymmetricKey(size: .init(bitCount: n * 8)).withUnsafeBytes { Data($0) }) }
    private static func base64URL(_ d: Data) -> String { d.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
}

extension ToneService.Store {
    @MainActor static let keychain: Self = {
        @MainActor func item(_ more: [CFString: Any] = [:]) -> CFDictionary {
            more.merging([kSecClass: kSecClassGenericPassword, kSecAttrService: "HX Preset Builder", kSecAttrAccount: "TONE3000"]) { a, _ in a } as CFDictionary
        }
        return Self {
            var out: CFTypeRef?
            return SecItemCopyMatching(item([kSecReturnData: true]), &out) == errSecSuccess ? out as? Data : nil
        } save: { d in
            SecItemDelete(item())
            if let d { SecItemAdd(item([kSecValueData: d]), nil) }
        }
    }()
}

/// What it sends, as far as the app uses it.
struct Tone: Decodable, Identifiable, Equatable {
    struct User: Decodable, Equatable { var username: String?, avatar_url: String? }
    var id: Int, title: String, description: String?, gear: String?, format: String?, images: [String]?, user: User?, license: String?, url: String?, a2_models_count: Int?
    /// Whether it's one of the person's favorites.
    var is_favorite: Bool?
    var isUsable: Bool { format == "nam" && a2_models_count ?? 1 > 0 }
    var creator: String { "@\(user?.username ?? "?")" }
    var gearName: String {
        let names = ["amp": "Amp", "amp-cab": "Amp + Cab", "full-rig": "Amp + Cab", "pedal": "Pedal", "outboard": "Outboard", "cab": "Cabinet", "space": "Space", "experimental": "Experimental"]
        return gear.map { names[$0] ?? $0 } ?? "?"
    }
    var picture: URL? { Self.web(images?.first) }
    var page: URL? { Self.web(url) }
    static func web(_ s: String?) -> URL? { s.flatMap { URL(string: $0) }.flatMap { $0.scheme == "https" ? $0 : nil } }
}
struct ToneCapture: Decodable, Identifiable, Equatable { var id: Int, name: String, model_url: String? }
struct Page<T: Decodable>: Decodable { var data: [T]? }

/// The TONE3000 window: picking a tone, and saving its captures on the unit.
@MainActor @Observable final class ToneLibrary {
    enum Tab: String, CaseIterable, Identifiable {
        case favorited, downloaded, created, trending, latest
        var id: Self { self }
        var name: String { self == .favorited ? "Favorites" : rawValue.capitalized }
    }

    private(set) var isSignedIn: Bool
    private(set) var user: Tone.User?
    private(set) var tab = Tab.favorited
    /// nil while loading.
    private(set) var tones: [Tone]? = []
    private(set) var tone: Tone?
    private(set) var captures: [ToneCapture]? = []
    /// Why a capture can't be played.
    private(set) var unplayable: [Int: String] = [:]
    private(set) var isBusy = false
    private(set) var status = ""
    private(set) var isProblem = false
    /// Where the next capture goes: the first empty slot that NAM reaches, unless another is picked.
    var slot: Int {
        get { picked ?? SlotCapture.slots.first { entry($0) == nil } ?? SlotCapture.slots.upperBound }
        set { picked = newValue }
    }
    private var picked: Int?
    /// The MD5 of what was made of each capture.
    private var saved: [Int: String] = [:]
    private(set) var key: String

    /// For as long as the app runs.
    @ObservationIgnored private var converted: [Int: (samples: [UInt8], warning: String?)] = [:]
    /// Told the MD5 of each capture that goes to the unit.
    @ObservationIgnored var willSave: (String) -> Void = { _ in }
    /// TONE3000's own pages. One that is open stays where it was while a tone is looked at.
    let page = TonePage()
    private var isBrowsing = false
    /// The page is in front, and not a tone.
    var showsPage: Bool { isBrowsing && page.web != nil }
    @ObservationIgnored private var listed = ContinuousClock.now
    /// Favorites being changed.
    private(set) var marking: Set<Int> = []
    /// What they were changed to since a list was last asked for: its answer may be from before.
    @ObservationIgnored private var marked: [Int: Bool] = [:]
    @ObservationIgnored private let service: ToneService
    @ObservationIgnored private let unit: UnitLibrary
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private let defaults: UserDefaults
    /// Asks before a slot's content is replaced.
    @ObservationIgnored var confirm: (String, String) -> Bool = { title, text in
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.addButton(withTitle: "Replace"); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    init(unit: UnitLibrary, folder: URL?, defaults: UserDefaults = .standard, service: ToneService? = nil) {
        self.unit = unit; self.folder = folder; self.defaults = defaults
        self.service = service ?? ToneService(key: { defaults.string(forKey: "tone3000Key") ?? "" }, browse: page.open)
        key = defaults.string(forKey: "tone3000Key") ?? ""
        isSignedIn = self.service.isSignedIn
    }

    private func say(_ s: String, problem: Bool = false) { status = s; isProblem = problem }
    private func tell(_ e: Error) {
        isSignedIn = service.isSignedIn
        if !(e is CancellationError) { say(e.localizedDescription, problem: true) }
    }

    /// The person's own publishable key.
    func setKey(_ s: String) {
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.hasPrefix("t3k_cs_") { return say("That's the secret key, which no app should have. Use the publishable one (t3k_pub_…).", problem: true) }
        guard k.isEmpty || k.hasPrefix("t3k_pub_") else { return say("A publishable key starts with t3k_pub_.", problem: true) }
        key = k
        defaults.set(k, forKey: "tone3000Key")
        say("")
    }
    /// Shows TONE3000's page: the one that is open, or a new one until a tone is picked in it.
    func browse() async {
        isBrowsing = true
        page.isQuiet = false
        guard page.web == nil else { return }
        do {
            let was = isSignedIn, picked = try await service.select()
            isSignedIn = service.isSignedIn
            say("")
            if isSignedIn, !was || user == nil { await start() }
            if let picked, isSignedIn { await open(picked) }
        } catch { tell(error) }
    }
    /// The window opens with TONE3000's page beside the list, unless a tone is open.
    func arrive() async {
        guard isSignedIn else { return }
        if tone == nil { Task { await browse() } }
        await start()
    }
    func leave() {
        page.close()
        tone = nil; captures = []
    }
    func signOut() {
        page.close()
        service.signOut()
        TonePage.forget()
        isSignedIn = false; user = nil; tones = []; tone = nil; captures = []
        say("")
    }
    func start() async {
        guard isSignedIn else { return }
        user = try? await service.get("user")
        await show(tab)
    }
    func show(_ t: Tab) async {
        tab = t; tones = nil
        do {
            let l = try await list(t)
            if tab == t { tones = l }
        } catch { if tab == t { tones = []; tell(error) } }
    }
    private func list(_ t: Tab) async throws -> [Tone] {
        listed = .now
        marked = marked.filter { marking.contains($0.key) }
        let p: Page<Tone> = try await service.get("tones/\(t.rawValue)", t == .trending || t == .latest ? [:] : ["page_size": "50"])
        return (p.data ?? []).filter(\.isUsable).map { x in
            var x = x
            x.is_favorite = marked[x.id] ?? x.is_favorite ?? (t == .favorited)
            return x
        }
    }
    /// One taken out of the favorites stays in their list until it's loaded again, to put it back with another click.
    func toggleFavorite(_ t: Tone) async {
        guard !marking.contains(t.id) else { return }
        let on = t.is_favorite != true
        func show(_ on: Bool) {
            marked[t.id] = on
            if let i = tones?.firstIndex(where: { $0.id == t.id }) { tones![i].is_favorite = on }
            if tone?.id == t.id { tone!.is_favorite = on }
        }
        marking.insert(t.id)
        show(on)
        do { try await service.setFavorite(on, t.id); say("") } catch { show(!on); tell(error) }
        marking.remove(t.id)
    }
    /// Brings the list up to date with what was done in the page, such as a new favorite. Not more than once every few seconds.
    func refresh() async {
        guard isSignedIn, page.web != nil, tones != nil, listed.duration(to: .now) > .seconds(3) else { return }
        let t = tab
        if let l = try? await list(t), tab == t, tones != nil { tones = l }
    }
    func open(_ id: Int) async {
        isBrowsing = false
        page.isQuiet = true
        captures = nil
        do {
            var t: Tone = try await service.get("tones/\(id)")
            t.is_favorite = marked[id] ?? t.is_favorite ?? tones?.first { $0.id == id }?.is_favorite
            tone = t
            let p: Page<ToneCapture> = try await service.get("models", ["tone_id": "\(id)", "architecture": "2", "page_size": "100"])
            if tone?.id == id { captures = p.data ?? [] }
        } catch { captures = []; tell(error) }
    }

    // MARK: The unit

    var canSend: Bool { unit.isConnected && unit.irEntries != nil && !unit.isBusy && !isBusy }
    private func entry(_ slot: Int) -> IREntry? { unit.irEntries?.first { $0.slot == slot && !$0.md5.isEmpty } }
    /// The slot the unit holds a capture in, for one that was saved since the app was opened.
    func slot(of c: ToneCapture) -> Int? { saved[c.id].flatMap { m in unit.irEntries?.first { $0.md5 == m }?.slot } }

    func save(_ c: ToneCapture) async {
        guard canSend else { return }
        isBusy = true
        defer { isBusy = false }
        let slot = slot
        do {
            if converted[c.id] == nil {
                say("Getting “\(c.name)” from TONE3000…")
                guard let url = Tone.web(c.model_url) else { throw ToneService.Failure("TONE3000 has no file for it.") }
                let file = try await service.get(url)
                do {
                    converted[c.id] = try await Task.detached { let n = try NAMCapture(file: file); return (try n.samples(), n.warning) }.value
                } catch {
                    unplayable[c.id] = error.localizedDescription
                    return say("“\(c.name)” can't play on the HX Effects.", problem: true)
                }
            }
            let made = converted[c.id]!, new = SlotCapture(name: c.name, samples: made.samples)
            saved[c.id] = new.md5
            if let there = self.slot(of: c) { return say("“\(c.name)” is in slot \(there) already.") }
            if let old = entry(slot) {
                guard confirm("Replace what slot \(slot) holds?", "“\(old.name)” is replaced by “\(new.name)”. A copy is kept on this Mac.") else { return say("Nothing saved.") }
            }
            say("Saving it in slot \(slot)…")
            willSave(new.md5)
            try await unit.store(new, in: slot, keepCopy: try copy())
            picked = nil
            say("“\(new.name)” is in slot \(slot)." + (made.warning.map { " " + $0 } ?? ""))
        } catch { tell(error) }
    }
    /// A .wav that HX Edit imports.
    private func copy() throws -> @Sendable (IREntry, [UInt8]) throws -> Void {
        try irCopies(in: folder)
    }
}

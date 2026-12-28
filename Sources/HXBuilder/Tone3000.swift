import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import HXCore
import HXUSB
import Observation
import Security
import Synchronization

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
         browse: @escaping @MainActor (URL) async throws -> URL = { try await SignInWindow().open($0) }) {
        self.key = key; self.store = store; self.fetch = fetch; self.browse = browse
        tokens = store.load().flatMap { try? JSONDecoder().decode(Tokens.self, from: $0) }
    }
    var isSignedIn: Bool { tokens != nil }
    func signOut() { keep(nil) }
    private func keep(_ t: Tokens?) {
        tokens = t
        store.save(t.flatMap { try? JSONEncoder().encode($0) })
    }

    /// TONE3000's Select page: sign-in, its tone browser, and back with the tone picked. nil: none was, or it was closed.
    func select() async throws -> Int? {
        guard !key().isEmpty else { throw Failure("TONE3000 needs a key first.") }
        let verifier = Self.random(32), state = Self.random(16)
        var c = URLComponents(url: Self.api.appending(path: "oauth/authorize"), resolvingAgainstBaseURL: false)!
        c.queryItems = [("client_id", key()), ("redirect_uri", Self.redirect), ("response_type", "code"), ("state", state), ("code_challenge_method", "S256"),
                        ("code_challenge", Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))), ("prompt", "select_tone"), ("format", "nam"),
                        ("architecture", "2"), ("menubar", "true"), ("preview", "true")].map { URLQueryItem(name: $0.0, value: $0.1) }
        let back: URL
        do { back = try await browse(c.url!) } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin { return nil }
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
    func get(_ url: URL) async throws -> Data {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { throw Failure("TONE3000 gave an address that can't be used.") }
        var r = URLRequest(url: url)
        if host == "tone3000.com" || host.hasSuffix(".tone3000.com") {
            if let t = tokens, t.until < .now { try await refresh(t) }
            guard let t = tokens else { throw Self.signedOut }
            r.setValue("Bearer \(t.access)", forHTTPHeaderField: "Authorization")
        }
        let (d, response) = try await fetch(r)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return d
        case 401: keep(nil); throw Self.signedOut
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

/// The system's own sign-in window: the app never sees the password.
@MainActor private final class SignInWindow: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    func open(_ url: URL) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { answer in
            let done = Once(answer)
            let s = ASWebAuthenticationSession(url: url, callback: .customScheme(ToneService.scheme)) { @Sendable back, error in
                done.resume(with: back.map { .success($0) } ?? .failure(error ?? ToneService.Failure("The sign-in window closed.")))
            }
            s.presentationContextProvider = self
            session = s
            if !s.start() { done.resume(with: .failure(ToneService.Failure("The sign-in window didn't open."))) }
        }
    }
    func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
}

/// Whichever answer comes first.
private final class Once: Sendable {
    private let waiting: Mutex<CheckedContinuation<URL, Error>?>
    init(_ c: CheckedContinuation<URL, Error>) { waiting = Mutex(c) }
    func resume(with r: Result<URL, Error>) { waiting.withLock { c in defer { c = nil }; return c }?.resume(with: r) }
}

/// What it sends, as far as the app uses it.
struct Tone: Decodable, Identifiable, Equatable {
    struct User: Decodable, Equatable { var username: String?, avatar_url: String? }
    var id: Int, title: String, description: String?, gear: String?, format: String?, images: [String]?, user: User?, license: String?, url: String?, a2_models_count: Int?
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

/// The TONE3000 window: picking a tone, hearing its captures on the unit, keeping one.
@MainActor @Observable final class ToneLibrary {
    enum Tab: String, CaseIterable, Identifiable {
        case favorited, downloaded, created, trending, latest
        var id: Self { self }
        var name: String { self == .favorited ? "Favorites" : rawValue.capitalized }
    }
    struct Heard: Equatable { var capture: ToneCapture, tone: Tone, samples: [UInt8], slot: Int }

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
    private(set) var heard: Heard?
    var slot: Int { didSet { defaults.set(slot, forKey: "tone3000Slot") } }
    private(set) var key: String

    /// For as long as the app runs, to go back and forth between captures.
    @ObservationIgnored private var converted: [Int: (samples: [UInt8], warning: String?)] = [:]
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
        self.service = service ?? ToneService(key: { defaults.string(forKey: "tone3000Key") ?? "" })
        key = defaults.string(forKey: "tone3000Key") ?? ""
        isSignedIn = self.service.isSignedIn
        let s = defaults.integer(forKey: "tone3000Slot")
        slot = SlotCapture.slots.contains(s) ? s : SlotCapture.slots.upperBound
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
    func browse() async {
        do {
            let was = isSignedIn, picked = try await service.select()
            isSignedIn = service.isSignedIn
            say("")
            if isSignedIn, !was || user == nil { await start() }
            if let picked, isSignedIn { await open(picked) }
        } catch { tell(error) }
    }
    func signOut() {
        service.signOut()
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
            let p: Page<Tone> = try await service.get("tones/\(t.rawValue)", t == .trending || t == .latest ? [:] : ["page_size": "50"])
            if tab == t { tones = (p.data ?? []).filter(\.isUsable) }
        } catch { if tab == t { tones = []; tell(error) } }
    }
    func open(_ id: Int) async {
        captures = nil
        do {
            let t: Tone = try await service.get("tones/\(id)")
            tone = t
            let p: Page<ToneCapture> = try await service.get("models", ["tone_id": "\(id)", "architecture": "2", "page_size": "100"])
            if tone?.id == id { captures = p.data ?? [] }
        } catch { captures = []; tell(error) }
    }

    // MARK: The unit

    var canSend: Bool { unit.isConnected && unit.irEntries != nil && !unit.isBusy && !isBusy }
    private func entry(_ slot: Int) -> IREntry? { unit.irEntries?.first { $0.slot == slot && !$0.md5.isEmpty } }
    /// What this window last put in a slot to be heard, which it may replace without asking.
    private func auditioned(_ slot: Int) -> String? { defaults.string(forKey: "tone3000Heard\(slot)") }

    func audition(_ c: ToneCapture) async {
        guard canSend, let tone else { return }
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
            let made = converted[c.id]!
            let new = SlotCapture(name: c.name, samples: made.samples), old = entry(slot)
            let isOwn = old == nil || old!.md5 == auditioned(slot) || old!.md5 == new.md5
            guard isOwn || confirm("Use slot \(slot) for listening?", "It holds “\(old!.name)”, which is replaced. A copy is kept on this Mac.") else { return say("Nothing sent. Pick another slot for listening.") }
            say("Sending it to slot \(slot)…")
            try await unit.store(new, in: slot, keepCopy: isOwn ? nil : try copy())
            defaults.set(new.md5, forKey: "tone3000Heard\(slot)")
            heard = Heard(capture: c, tone: tone, samples: made.samples, slot: slot)
            say("In slot \(slot): play it with NAM A2 Lite on Model \(slot)." + (made.warning.map { " " + $0 } ?? ""))
        } catch { tell(error) }
    }
    /// The capture being heard, in a slot where the next one won't replace it.
    func keep(in slot: Int, as name: String) async {
        guard canSend, let heard else { return }
        guard slot != heard.slot else { return say("That's the slot for listening: the next capture would replace it.", problem: true) }
        let new = SlotCapture(name: name, samples: heard.samples), old = entry(slot)
        if let old {
            if old.md5 == new.md5 { return say("Slot \(slot) holds it already, as “\(old.name)”.") }
            guard confirm("Replace what slot \(slot) holds?", "“\(old.name)” is replaced by “\(new.name)”. A copy is kept on this Mac.") else { return say("Nothing kept.") }
        }
        isBusy = true
        defer { isBusy = false }
        do {
            say("Copying it to slot \(slot)…")
            try await unit.store(new, in: slot, keepCopy: try copy())
            defaults.removeObject(forKey: "tone3000Heard\(slot)")
            say("Kept in slot \(slot) as “\(new.name)”.")
        } catch { tell(error) }
    }
    /// A .wav that HX Edit imports.
    private func copy() throws -> @Sendable (IREntry, [UInt8]) throws -> Void {
        guard let folder else { throw ToneService.Failure("There's nowhere to keep a copy of what would be replaced.") }
        return { e, samples in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = "IR \(e.slot) \(e.name) \(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true)))".replacing("/", with: "-").replacing(":", with: ".")
            try irWave(samples).write(to: folder.appending(path: name + ".wav"), options: .withoutOverwriting)
        }
    }
}

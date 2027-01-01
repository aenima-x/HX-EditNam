import Foundation
@testable import HXCore
@testable import HXUSB
@testable import MadeUpUnit
import Testing
@testable import HXBuilder

/// A made-up TONE3000, and a made-up unit to hear it on.
@MainActor final class ToneSetUp {
    let app: AppController, unit: FakeUnit, folder: URL, defaults = UserDefaults(suiteName: "hx-tests-\(UUID().uuidString)")!
    var requests: [URLRequest] = []
    var authorize: [String: String] = [:]
    var stored: Data?
    var answers: [String: (Int, String)] = [:]
    /// What the sign-in page comes back with, but for the state.
    var comesBack = "code=abc&tone_id=7", state: String?
    /// A made-up page to open in the app's own view.
    var opens: URL?
    var asked: [String] = [], says = true
    private(set) var service: ToneService!
    private(set) var tones: ToneLibrary!

    init(signedIn: Bool = true, expired: Bool = false) async throws {
        (app, unit, folder) = try await start()
        defaults.set("t3k_pub_test", forKey: "tone3000Key")
        if signedIn { stored = try JSONEncoder().encode(ToneService.Tokens(access: "old", refresh: "again", until: .now + (expired ? -5 : 3600))) }
        let tone = #"{"id":7,"title":"Plexi","description":"Loud.","gear":"amp","format":"nam","images":[],"user":{"username":"someone","avatar_url":null},"license":"cc-by","url":"https://www.tone3000.com/tones/7","a2_models_count":3}"#
        answers = [
            "/oauth/token": (200, #"{"access_token":"new","refresh_token":"more","expires_in":3600}"#), "/user": (200, #"{"username":"me"}"#),
            "/tones/favorited": (200, #"{"data":[\#(tone),{"id":8,"title":"An IR","format":"ir"},{"id":9,"title":"A1 only","format":"nam","a2_models_count":0}]}"#),
            "/tones/7": (200, tone),
            "/models": (200, #"{"data":[{"id":1,"name":"Clean","model_url":"https://www.tone3000.com/api/v1/f/1"},{"id":2,"name":"Crunch","model_url":"https://files.example/2"},{"id":3,"name":"Odd","model_url":"https://www.tone3000.com/api/v1/f/3"}]}"#),
            "/f/1": (200, String(decoding: madeUpCapture(seed: 1), as: UTF8.self)), "/2": (200, String(decoding: madeUpCapture(seed: 2), as: UTF8.self)), "/f/3": (200, "{}"),
        ]
        service = ToneService(key: { [defaults] in defaults.string(forKey: "tone3000Key")! }, store: .init(load: { self.stored }, save: { self.stored = $0 })) { r in
            self.requests.append(r)
            let (n, body) = self.answers[r.url!.path().replacing("/api/v1", with: "")] ?? (404, "")
            return (Data(body.utf8), HTTPURLResponse(url: r.url!, statusCode: n, httpVersion: nil, headerFields: nil)!)
        } browse: { url in
            if let u = self.opens { return try await self.tones.page.open(u) }
            self.authorize = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            return URL(string: "\(ToneService.redirect)?\(self.comesBack)&state=\(self.state ?? self.authorize["state"]!)")!
        }
        tones = ToneLibrary(unit: app.unit, folder: folder, defaults: defaults, service: service)
        tones.confirm = { title, _ in self.asked.append(title); return self.says }
    }
    func bearer(_ path: String) -> [String?] { requests.filter { $0.url!.path().hasSuffix(path) }.map { $0.value(forHTTPHeaderField: "Authorization") } }
}

@MainActor @Suite struct ToneTests {
    @Test func signsInAndOpensThePick() async throws {
        let t = try await ToneSetUp(signedIn: false), l = t.tones!
        #expect(!l.isSignedIn)
        #expect(t.tones.page.web == nil)
        await l.browse()
        #expect(l.isSignedIn && l.tone?.id == 7 && l.captures?.count == 3 && l.user?.username == "me" && !l.isProblem)
        #expect(l.tones?.map(\.id) == [7])                      // only what the unit can play
        #expect(t.authorize["client_id"] == "t3k_pub_test" && t.authorize["redirect_uri"] == ToneService.redirect && t.authorize["code_challenge_method"] == "S256")
        let body = String(decoding: t.requests[0].httpBody!, as: UTF8.self)
        #expect(body.contains("code=abc") && body.contains("redirect_uri=hx-preset-builder%3A%2F%2Fcallback") && body.contains("code_verifier="))
        #expect(t.bearer("/user") == ["Bearer new"] && t.stored != nil)
        l.signOut()
        #expect(!l.isSignedIn && t.stored == nil && l.tone == nil)
    }

    @Test func anAnswerToAnotherSignInIsRefused() async throws {
        let t = try await ToneSetUp(signedIn: false)
        t.state = "other"
        await t.tones.browse()
        #expect(!t.tones.isSignedIn && t.tones.isProblem && t.requests.isEmpty)
    }

    /// TONE3000's page is shown in the app, and comes back by going to the app's address.
    @Test func thePageComesBack() async throws {
        func eventually(_ done: () -> Bool) async throws {
            for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(done())
        }
        func site(_ script: String) -> URL { URL(string: "data:text/html;base64," + Data("<h1>Made up</h1><script>\(script)</script>".utf8).base64EncodedString())! }
        let p = TonePage(), back = "\(ToneService.redirect)?code=abc&tone_id=7"
        #expect(try await p.open(site("location.href = '\(back)'")).absoluteString == back)
        #expect(p.web == nil)
        // closed, or opened again: the one before ends
        let first = Task { try await p.open(site("")) }
        try await eventually { p.web != nil && !p.isLoading }
        let old = p.web, second = Task { try await p.open(site("")) }
        await #expect(throws: CancellationError.self) { try await first.value }
        try await eventually { p.web != nil && p.web !== old }
        p.close()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(p.web == nil)
        // nobody answers at this address
        let none = Task { try await p.open(URL(string: "https://127.0.0.1:49151/")!) }
        try await eventually { p.problem != nil }
        p.close()
        _ = await none.result
        #expect(p.problem == nil)
    }

    /// The page waits where it was while a tone is looked at, and the list takes what was done in it.
    @Test func thePageStaysBesideTheList() async throws {
        func eventually(_ done: () -> Bool) async throws {
            for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(done())
        }
        let t = try await ToneSetUp(), l = t.tones!
        t.opens = URL(string: "data:text/html,<h1>Made up</h1>")
        await l.arrive()                                            // the window opens
        try await eventually { l.showsPage && !l.page.isLoading }
        let web = l.page.web, before = t.answers["/tones/favorited"]!.1
        await l.open(7)
        #expect(!l.showsPage && l.tone?.id == 7 && l.captures?.count == 3 && l.page.web === web)
        await l.browse()
        #expect(l.showsPage && l.page.web === web && l.tone?.id == 7)
        t.answers["/tones/favorited"]!.1 = before.replacing(#""id":8,"title":"An IR","format":"ir""#, with: #""id":8,"title":"New","format":"nam""#)
        await l.refresh()
        try await Task.sleep(for: .seconds(3.1))
        await l.refresh()
        #expect(l.tones?.map(\.id) == [7, 8])
        #expect(t.bearer("/tones/favorited").count == 2)            // the first came too soon after the list
        l.leave()                                                   // and closes
        #expect(!l.showsPage && l.page.web == nil && !l.isProblem && l.tone == nil)
        await l.refresh()
        #expect(t.bearer("/tones/favorited").count == 2)
    }

    /// The heart, in the list and beside the tone.
    @Test func changesTheFavorites() async throws {
        let t = try await ToneSetUp(), l = t.tones!
        func heart(_ i: Int = 0) -> Bool? { l.tones?[i].is_favorite }
        func sent() -> [String] { t.requests.filter { $0.url!.path().hasSuffix("/favorite") }.map { "\($0.httpMethod!) \($0.url!.path().replacing("/api/v1", with: ""))" } }
        await l.show(.favorited)
        await l.open(7)
        #expect(heart() == true && l.tone?.is_favorite == true)
        t.answers["/tones/7/favorite"] = (204, "")
        await l.toggleFavorite(l.tones![0])
        #expect(heart() == false && l.tone?.is_favorite == false && l.tones?.count == 1 && !l.isProblem && sent() == ["DELETE /tones/7/favorite"])
        t.answers["/tones/7/favorite"] = (200, "{}")
        await l.toggleFavorite(l.tone!)
        #expect(heart() == true && l.tone?.is_favorite == true && sent().last == "PUT /tones/7/favorite")
        #expect(t.bearer("/favorite") == ["Bearer old", "Bearer old"])
        // refused, it goes back to what it was
        t.answers["/tones/7/favorite"] = (403, "")
        await l.toggleFavorite(l.tones![0])
        #expect(heart() == true && l.tone?.is_favorite == true && l.isProblem && l.isSignedIn && l.marking.isEmpty)
        // in the other lists it's as TONE3000 says
        t.answers["/tones/trending"] = (200, t.answers["/tones/favorited"]!.1.replacing(#""id":7,"#, with: #""id":7,"is_favorite":true,"#).replacing(#""id":8,"title":"An IR","format":"ir""#, with: #""id":8,"title":"New","format":"nam""#))
        await l.show(.trending)
        #expect(l.tones?.map(\.is_favorite) == [true, false])
    }

    @Test func wherePagesGo() {
        func way(_ s: String, link: Bool = false, whole: Bool = true) -> TonePage.Way { TonePage.way(to: URL(string: s)!, isLink: link, isWhole: whole) }
        #expect(way("https://www.tone3000.com/tones/7", link: true) == .show && way("https://tone3000.com") == .show)
        #expect(way("hx-preset-builder://callback?code=1") == .comeBack && way("hx-preset-builder://callback?code=1", whole: false) == .nowhere)
        #expect(way("https://www.youtube.com/x", link: true) == .browser && way("https://nottone3000.com", link: true) == .browser)
        #expect(way("https://sign-in.example") == .show)            // sent there by the page itself
        #expect(way("http://www.tone3000.com") == .nowhere && way("file:///etc/hosts", link: true) == .nowhere && way("mailto:a@example.com", link: true) == .nowhere)
        #expect(way("https://player.example", whole: false) == .show)
    }

    @Test func staysSignedInUnlessToldOtherwise() async throws {
        let good = try await ToneSetUp(expired: true)
        await good.tones.show(.favorited)
        #expect(good.bearer("/tones/favorited") == ["Bearer new"])
        for (status, stays) in [(503, true), (400, false)] {
            let t = try await ToneSetUp(expired: true)
            t.answers["/oauth/token"] = (status, "{}")
            await t.tones.show(.favorited)
            #expect(t.tones.isSignedIn == stays && (t.stored != nil) == stays && t.tones.isProblem)
        }
        let revoked = try await ToneSetUp()
        revoked.answers["/tones/favorited"] = (401, "")
        await revoked.tones.show(.favorited)
        #expect(!revoked.tones.isSignedIn && revoked.stored == nil)
    }

    @Test func onlyAPublishableKey() async throws {
        let l = try await ToneSetUp(signedIn: false).tones!
        for bad in ["t3k_cs_secret", "hello"] { l.setKey(bad); #expect(l.key == "t3k_pub_test" && l.isProblem) }
        l.setKey(" t3k_pub_mine\n")
        #expect(l.key == "t3k_pub_mine" && !l.isProblem)
    }

    @Test func saves() async throws {
        let t = try await ToneSetUp(), l = t.tones!, u = t.unit
        defer { try? FileManager.default.removeItem(at: t.folder) }
        await l.open(7)
        let c = l.captures!, first = l.slot, irs = t.app.irs
        l.willSave = { irs.learn($0, true) }                    // as the app does
        // each to the first empty slot, with no question
        #expect(u.irs[first] == nil && (1..<first).allSatisfy { u.irs[$0] != nil } && l.slot(of: c[0]) == nil)
        await l.save(c[0])
        #expect(u.irs[first]?.name == "Clean" && l.slot(of: c[0]) == first && t.asked.isEmpty && !l.isProblem)
        #expect(irs.isNAM(first) == true)
        #expect(u.irs[first]!.samples.count == 8192 && Array(u.irs[first]!.samples[8..<12]) == [0, 0, 0x40, 0x40])       // 3 channels: not the muted one
        let next = l.slot
        #expect(next > first)
        await l.save(c[0])                                      // it's there already
        #expect(u.irs[next] == nil && l.status.contains("slot \(first) already") && l.slot == next)
        await l.save(c[1])
        #expect(u.irs[next]?.name == "Crunch" && u.irs[first]?.name == "Clean" && t.app.unit.irs?[next] == "Crunch")
        #expect(t.bearer("/f/1") == ["Bearer old"] && t.bearer("/2") == [nil])       // the sign-in goes to TONE3000 alone
        await l.save(c[2])
        #expect(l.unplayable[3] != nil && l.isProblem && t.asked.isEmpty && !FileManager.default.fileExists(atPath: t.folder.path))
        #expect(u.problems == [] && !u.requests.contains(8))
    }

    @Test func asksBeforeItReplaces() async throws {
        let t = try await ToneSetUp(), l = t.tones!, u = t.unit
        defer { try? FileManager.default.removeItem(at: t.folder) }
        await l.open(7)
        let c = l.captures!, first = l.slot
        await l.save(c[0])
        let was = u.irs[first]!.samples
        l.slot = first
        t.says = false
        await l.save(c[1])
        #expect(t.asked.count == 1 && u.irs[first]?.name == "Clean" && l.slot == first)
        t.says = true
        await l.save(c[1])
        #expect(t.asked.count == 2 && u.irs[first]?.name == "Crunch" && l.slot(of: c[0]) == nil && l.slot(of: c[1]) == first && l.slot != first)
        let copies = try FileManager.default.contentsOfDirectory(at: t.folder, includingPropertiesForKeys: nil)
        #expect(copies.count == 1 && copies[0].pathExtension == "wav")
        #expect(try Array(Data(contentsOf: copies[0]).dropFirst(44)) == was)
        #expect(u.problems == [] && !u.requests.contains(8))
    }
}

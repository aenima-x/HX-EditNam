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

    @Test func hears() async throws {
        let t = try await ToneSetUp(), l = t.tones!, u = t.unit
        defer { try? FileManager.default.removeItem(at: t.folder) }
        await l.open(7)
        let c = l.captures!
        await l.audition(c[0])
        #expect(l.heard?.slot == 21 && u.irs[21]?.name == "Clean" && t.asked.isEmpty && !l.isProblem)
        #expect(u.irs[21]!.samples.count == 8192 && Array(u.irs[21]!.samples[8..<12]) == [0, 0, 0x40, 0x40])       // 3 channels: not the muted one
        await l.audition(c[1])                                  // over its own: no question
        #expect(u.irs[21]?.name == "Crunch" && t.asked.isEmpty)
        #expect(t.bearer("/f/1") == ["Bearer old"] && t.bearer("/2") == [nil])       // the sign-in goes to TONE3000 alone
        await l.audition(c[2])
        #expect(l.unplayable[3] != nil && l.isProblem && u.irs[21]?.name == "Crunch")

        #expect(u.problems == [] && !u.requests.contains(8))
    }

    @Test func keeps() async throws {
        let t = try await ToneSetUp(), l = t.tones!, u = t.unit
        defer { try? FileManager.default.removeItem(at: t.folder) }
        await l.open(7)
        let c = l.captures!
        await l.audition(c[0])
        await l.keep(in: 21, as: "Mine")
        #expect(l.isProblem && u.irs[21]?.name == "Clean")
        await l.keep(in: 4, as: "Mine")
        #expect(u.irs[4]?.name == "Mine" && u.irs[4]!.samples == u.irs[21]!.samples && t.app.unit.irs?[4] == "Mine")
        #expect(!FileManager.default.fileExists(atPath: t.folder.path))

        // somebody else's is asked about, and a copy kept
        l.slot = 4
        t.says = false
        await l.audition(c[1])
        #expect(t.asked.count == 1 && u.irs[4]?.name == "Mine")
        t.says = true
        await l.audition(c[1])
        #expect(t.asked.count == 2 && u.irs[4]?.name == "Crunch")
        let copies = try FileManager.default.contentsOfDirectory(at: t.folder, includingPropertiesForKeys: nil)
        #expect(copies.count == 1 && copies[0].pathExtension == "wav")
        #expect(try Array(Data(contentsOf: copies[0]).dropFirst(44)) == u.irs[21]!.samples)
        #expect(u.problems == [] && !u.requests.contains(8))
    }
}

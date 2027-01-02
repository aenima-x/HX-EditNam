import Foundation
import Observation
import SwiftUI

/// Whether GitHub has a newer release than this one. It only tells: downloading and installing it is up to the person.
@MainActor @Observable final class Updates {
    nonisolated static let latest = URL(string: "https://api.github.com/repos/aenima-x/HX-EditNam/releases/latest")!

    /// 1.0.10 is after 1.0.9.
    struct Version: Comparable, CustomStringConvertible {
        let numbers: [Int]
        init?(_ s: String) {
            let parts = (s.hasPrefix("v") ? s.dropFirst() : s[...]).split(separator: ".", omittingEmptySubsequences: false).map { $0.allSatisfy { ("0"..."9").contains($0) } ? Int($0) : nil }
            guard (1...4).contains(parts.count), !parts.contains(nil) else { return nil }
            numbers = parts.compactMap { $0 }
        }
        var description: String { numbers.map(String.init).joined(separator: ".") }
        private var full: [Int] { numbers + Array(repeating: 0, count: 4 - numbers.count) }
        static func < (a: Self, b: Self) -> Bool { a.full.lexicographicallyPrecedes(b.full) }
        static func == (a: Self, b: Self) -> Bool { a.full == b.full }
        var page: URL { URL(string: "https://github.com/aenima-x/HX-EditNam/releases/tag/v\(self)")! }
    }
    enum Answer: Equatable { case newer(Version), none(Version), failed(String) }

    /// nil when the app runs without its bundle: then there's nothing to compare.
    let current: Version?
    /// The newest release seen, also in an earlier launch.
    private var seen: Version?
    private var dismissed: Version?
    private(set) var isChecking = false
    /// Once a day, when the app opens.
    var isAutomatic: Bool { didSet { defaults.set(!isAutomatic, forKey: "noUpdateChecks") } }
    /// The release to tell of.
    var available: Version? { current.flatMap { c in seen.flatMap { $0 > c && $0 != dismissed ? $0 : nil } } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    init(current: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, defaults: UserDefaults = .standard,
         fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession(configuration: .ephemeral).data(for: $0) }) {
        self.current = current.flatMap(Version.init); self.defaults = defaults; self.fetch = fetch
        isAutomatic = !defaults.bool(forKey: "noUpdateChecks")
        seen = defaults.string(forKey: "updateSeen").flatMap(Version.init)
        dismissed = defaults.string(forKey: "updateDismissed").flatMap(Version.init)
    }

    /// As the app opens: says nothing when it can't.
    func checkIfDue(now: Date = .now) async {
        let last = defaults.object(forKey: "updateChecked") as? Date ?? .distantPast
        guard isAutomatic, abs(now.timeIntervalSince(last)) > 86_400 else { return }
        if case .failed = await ask() { return }
        defaults.set(now, forKey: "updateChecked")
    }
    /// When the person asks. One they didn't want to hear of is told again.
    func check() async -> Answer {
        let a = await ask()
        if case .newer = a { dismissed = nil; defaults.removeObject(forKey: "updateDismissed") }
        return a
    }
    func dismiss() {
        dismissed = available
        defaults.set(dismissed?.description, forKey: "updateDismissed")
    }

    private func ask() async -> Answer {
        guard let current else { return .failed("This copy of the app doesn't know its version.") }
        struct Release: Decodable { var tag_name: String }
        isChecking = true
        defer { isChecking = false }
        var r = URLRequest(url: Self.latest, timeoutInterval: 15)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("HX-Effects-Editor", forHTTPHeaderField: "User-Agent")
        guard let (d, response) = try? await fetch(r) else { return .failed("GitHub can't be reached. Check your internet connection.") }
        guard (response as? HTTPURLResponse)?.statusCode == 200, let tag = try? JSONDecoder().decode(Release.self, from: d).tag_name, let v = Version(tag) else {
            return .failed("GitHub didn't say which version is the latest. Try again later.")
        }
        seen = v
        defaults.set(v.description, forKey: "updateSeen")
        return v > current ? .newer(v) : .none(current)
    }
}

struct UpdateNotice: View {
    @Environment(\.openURL) private var openURL
    let updates: Updates, version: Updates.Version
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
            Text("Version \(version.description) of the app is out. You have \(updates.current?.description ?? "?").")
            Spacer(minLength: 0)
            Button("See What's New") { openURL(version.page) }.help("Opens its page on GitHub, where you can download it")
            Button("Dismiss", systemImage: "xmark") { updates.dismiss() }.labelStyle(.iconOnly).buttonStyle(.plain).help("Don't tell me about this version again")
        }
        .font(.callout).panel()
    }
}

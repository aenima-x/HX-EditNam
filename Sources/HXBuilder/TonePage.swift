import AppKit
import Observation
import SwiftUI
import WebKit

/// TONE3000's own pages inside the app's window, to sign in and pick a tone. They come back by going to the app's address.
@MainActor @Observable final class TonePage: NSObject {
    /// The page, for as long as it is shown.
    private(set) var web: WKWebView?
    /// Where it is, as the bar shows it.
    private(set) var host = ""
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// Something has loaded: until then the page is blank, and white.
    private(set) var hasContent = false
    /// Why it didn't load.
    private(set) var problem: String?
    @ObservationIgnored private var first: URL?
    @ObservationIgnored private var waiting: CheckedContinuation<URL, Error>?
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []

    /// Shows the page until it comes back. Closed first, it throws `CancellationError`.
    func open(_ url: URL) async throws -> URL {
        close()
        let w = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        w.navigationDelegate = self; w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        w.underPageBackgroundColor = .windowBackgroundColor
        // WebKit tells these on the main thread
        func watch<T>(_ k: KeyPath<WKWebView, T>) -> NSKeyValueObservation { w.observe(k) { [weak self] _, _ in MainActor.assumeIsolated { self?.look() } } }
        watching = [watch(\.url), watch(\.isLoading), watch(\.canGoBack), watch(\.canGoForward)]
        first = url; web = w; isQuiet = false
        return try await withCheckedThrowingContinuation { c in
            waiting = c
            w.load(URLRequest(url: url))
            look()
        }
    }
    func close() { end(.failure(CancellationError())) }
    /// Its demos don't go on playing behind something else.
    var isQuiet = false { didSet { if isQuiet != oldValue { web?.setAllMediaPlaybackSuspended(isQuiet) } } }
    func reload() {
        guard let web, let first else { return }
        problem = nil
        if web.url == nil { web.load(URLRequest(url: first)) } else { web.reload() }
    }
    /// Signs out of the page as well.
    static func forget() {
        let all = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: all, modifiedSince: .distantPast) {}
    }

    private func look() {
        guard let web else { return }
        host = web.url?.host() ?? first?.host() ?? ""
        isLoading = web.isLoading; canGoBack = web.canGoBack; canGoForward = web.canGoForward
    }
    private func end(_ r: Result<URL, Error>) {
        watching = []
        web?.stopLoading(); web?.navigationDelegate = nil; web?.uiDelegate = nil
        web = nil; first = nil; problem = nil; hasContent = false; host = ""; isLoading = false; canGoBack = false; canGoForward = false
        let c = waiting
        waiting = nil
        c?.resume(with: r)
    }

    enum Way: Equatable { case show, comeBack, browser, nowhere }
    /// What to do with an address the page goes to. Links to other sites open in the browser.
    static func way(to url: URL, isLink: Bool, isWhole: Bool) -> Way {
        let scheme = url.scheme?.lowercased(), host = url.host()?.lowercased() ?? ""
        guard isWhole else { return ["https", "about", "blob", "data"].contains(scheme) ? .show : .nowhere }
        if scheme == ToneService.scheme { return .comeBack }
        if scheme == "about" { return .show }
        guard scheme == "https" else { return .nowhere }
        return isLink && host != "tone3000.com" && !host.hasSuffix(".tone3000.com") ? .browser : .show
    }
}

extension TonePage: WKNavigationDelegate, WKUIDelegate {
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = a.request.url else { return .cancel }
        if url == first { return .allow }
        // no target: a new window, which `createWebViewWith` answers
        guard let target = a.targetFrame else { return .allow }
        switch Self.way(to: url, isLink: a.navigationType == .linkActivated, isWhole: target.isMainFrame) {
        case .show: return .allow
        case .comeBack: end(.success(url))
        case .browser: NSWorkspace.shared.open(url)
        case .nowhere: break
        }
        return .cancel
    }
    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse) async -> WKNavigationResponsePolicy { r.canShowMIMEType ? .allow : .cancel }
    func webView(_ w: WKWebView, createWebViewWith _: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures _: WKWindowFeatures) -> WKWebView? {
        guard let url = a.request.url else { return nil }
        switch Self.way(to: url, isLink: true, isWhole: true) {
        case .show: w.load(a.request)
        case .comeBack: end(.success(url))
        case .browser: NSWorkspace.shared.open(url)
        case .nowhere: break
        }
        return nil
    }
    func webView(_ w: WKWebView, decideMediaCapturePermissionsFor _: WKSecurityOrigin, initiatedBy _: WKFrameInfo, type _: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
    func webView(_ w: WKWebView, didStartProvisionalNavigation _: WKNavigation!) { problem = nil }
    func webView(_ w: WKWebView, didCommit _: WKNavigation!) { hasContent = true }
    func webView(_ w: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError e: Error) {
        let e = e as NSError
        // stopped on purpose: by another address, or by `decidePolicyFor`
        if e.code == NSURLErrorCancelled || e.domain == "WebKitErrorDomain" && e.code == 102 { return }
        problem = e.localizedDescription
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }
}

/// The page, under a bar that says where it is.
struct TonePageView: View {
    let page: TonePage
    /// Beside the list there is nothing to go back to.
    var canClose = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if canClose {
                    Button("Close", systemImage: "xmark") { page.close() }.labelStyle(.titleAndIcon).help("Close TONE3000's page")
                    Divider().frame(height: 16)
                }
                Button("Back", systemImage: "chevron.left") { page.web?.goBack() }.disabled(!page.canGoBack)
                Button("Forward", systemImage: "chevron.right") { page.web?.goForward() }.disabled(!page.canGoForward)
                Button("Load Again", systemImage: "arrow.clockwise") { page.reload() }
                Spacer()
                if page.isLoading { ProgressView().controlSize(.small) }
                Label(page.host, systemImage: "lock.fill").labelStyle(.titleAndIcon).font(.callout).foregroundStyle(.secondary)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).padding(.horizontal, 14).padding(.vertical, 9).background(.bar)
            Divider()
            if let w = page.web { Page(web: w).id(ObjectIdentifier(w)).opacity(page.hasContent ? 1 : 0).overlay { trouble } }
        }
    }
    @ViewBuilder private var trouble: some View {
        if let p = page.problem {
            ContentUnavailableView {
                Label("TONE3000 Didn't Load", systemImage: "wifi.exclamationmark")
            } description: { Text(p) } actions: { Button("Try Again") { page.reload() } }
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
        }
    }
    private struct Page: NSViewRepresentable {
        let web: WKWebView
        func makeNSView(context _: Context) -> WKWebView { web }
        func updateNSView(_: WKWebView, context _: Context) {}
    }
}

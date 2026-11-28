import Foundation
import WebKit

/// Loads a page in an off-screen WKWebView (the phone's own browser engine and IP) and
/// returns the rendered HTML plus any <video> sources. Last-resort extractor.
@MainActor
final class WebRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var finished: CheckedContinuation<Void, Never>?
    private static var live: Set<WebRenderer> = []

    static func html(for url: URL, settle: Double = 3.5) async -> String? {
        let r = WebRenderer()
        live.insert(r)
        defer { live.remove(r) }
        return await r.render(url, settle: settle)
    }

    private func render(_ url: URL, settle: Double) async -> String? {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: cfg)
        wv.customUserAgent = Resolver.safariUA
        wv.navigationDelegate = self
        wv.isHidden = true
        webView = wv
        wv.load(URLRequest(url: url, timeoutInterval: 20))

        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            finished = c
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.finish() }
        }
        try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
        let js = """
        (() => {
          const vids = [...document.querySelectorAll('video, video source')]
            .map(e => e.currentSrc || e.src).filter(s => s && !s.startsWith('blob:'));
          return document.documentElement.outerHTML + vids.map(s => '<video src="' + s + '"></video>').join('');
        })()
        """
        let html = try? await wv.evaluateJavaScript(js) as? String
        wv.stopLoading()
        webView = nil
        return html
    }

    private func finish() {
        finished?.resume()
        finished = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // stay on http(s); don't bounce into the TikTok/Instagram apps
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        decisionHandler(scheme == "http" || scheme == "https" || scheme == "about" ? .allow : .cancel)
    }
}

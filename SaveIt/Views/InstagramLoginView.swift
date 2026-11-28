import SwiftUI
import WebKit

/// Instagram's own login page in a WKWebView, using a throw-away (non-persistent) WebKit store.
/// As soon as a real session exists, its cookies go to the Keychain and the web view is discarded.
struct InstagramLoginView: View {
    @Environment(\.dismiss) private var dismiss
    var onSignedIn: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill").foregroundStyle(Brand.accent)
                    Text("Sign in with your own account on Instagram's page below. SaveIt never sees your password. The session stays in this iPhone's Keychain and is only used to load stories you can already see.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(.secondarySystemBackground))
                IGWebView {
                    onSignedIn()
                    dismiss()
                }
            }
            .navigationTitle("Sign in to Instagram")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct IGWebView: UIViewRepresentable {
    var onLogin: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onLogin: onLogin) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.customUserAgent = Resolver.safariUA   // same UA the story requests use
        wv.navigationDelegate = context.coordinator
        context.coordinator.webView = wv
        wv.load(URLRequest(url: URL(string: "https://www.instagram.com/accounts/login/")!))
        context.coordinator.startPolling()
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        let onLogin: () -> Void
        private var timer: Timer?
        private var done = false

        init(onLogin: @escaping () -> Void) { self.onLogin = onLogin }

        func startPolling() {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.check() }
        }

        func stopPolling() { timer?.invalidate(); timer = nil }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { check() }

        private func check() {
            guard !done, let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.done else { return }
                if InstagramSession.save(cookies: cookies) {
                    self.done = true
                    self.stopPolling()
                    DispatchQueue.main.async { self.onLogin() }
                }
            }
        }
    }
}

import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// Share-sheet extension: grabs the shared link, downloads and saves to Photos right in the sheet.
/// Long YouTube videos (or failures) are handed to the main app with saveit://dl?url=...
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        model.close = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        model.openApp = { [weak self] url in self?.openMainApp(url) }
        let host = UIHostingController(rootView: ShareView(model: model))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)

        Task { @MainActor in
            let url = await extractURL()
            model.begin(with: url)
        }
    }

    private func extractURL() async -> URL? {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        var texts: [String] = []
        for item in items {
            for p in item.attachments ?? [] {
                if p.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let v = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) {
                    if let u = v as? URL, u.scheme?.hasPrefix("http") == true { return u }
                    if let s = v as? String { texts.append(s) }
                    if let d = v as? Data, let s = String(data: d, encoding: .utf8) { texts.append(s) }
                }
                if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let v = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) {
                    if let s = v as? String { texts.append(s) }
                    if let u = v as? URL { texts.append(u.absoluteString) }
                }
            }
            if let s = item.attributedContentText?.string { texts.append(s) }
        }
        for t in texts { if let u = LinkDetector.firstURL(in: t) { return u } }
        return nil
    }

    /// Share extensions can't call UIApplication.shared; walk the responder chain to the host's UIApplication
    /// and call -openURL:options:completionHandler: dynamically (works on iOS 16-18+).
    private func openMainApp(_ url: URL) {
        var responder: UIResponder? = self
        let openSel = sel_registerName("openURL:options:completionHandler:")
        while let r = responder {
            if r is UIApplication, r.responds(to: openSel), let imp = r.method(for: openSel) {
                typealias OpenFn = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let fn = unsafeBitCast(imp, to: OpenFn.self)
                fn(r, openSel, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = r.next
        }
        // older iOS fallback
        let sel = sel_registerName("openURL:")
        responder = self
        while let r = responder {
            if r.responds(to: sel) {
                _ = r.perform(sel, with: url)
                return
            }
            responder = r.next
        }
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum Phase: Equatable { case starting, working, done, failed }
    @Published var phase: Phase = .starting
    @Published var status = "Getting the link…"
    @Published var progress: Double?
    @Published var detail = ""
    @Published var link: URL?
    @Published var alwaysOpenApp = AppSettings.shared.alwaysOpenApp {
        didSet { AppSettings.shared.alwaysOpenApp = alwaysOpenApp }
    }
    var close: () -> Void = {}
    var openApp: (URL) -> Void = { _ in }
    private var task: Task<Void, Never>?

    func begin(with url: URL?) {
        guard let url else {
            phase = .failed
            status = "No link found"
            detail = "Share a post's link (Share › More › SaveIt), or copy it and paste it in the app."
            return
        }
        link = url
        let platform = LinkDetector.platform(of: url)
        // Long YouTube videos need a big download + merge: do that in the app (background download).
        // Instagram stories need the user's own sign-in, which only the main app holds.
        if alwaysOpenApp || (platform == .youtube && !LinkDetector.isYouTubeShort(url)) || StoryLink.parse(url)?.isInstagram == true {
            handOff()
            return
        }
        phase = .working
        let pipeline = SavePipeline(config: AppSettings.shared.resolverConfig(), downloader: Downloader(background: false), settings: AppSettings.shared)
        pipeline.onStatus = { [weak self] s in Task { @MainActor in self?.status = s } }
        pipeline.onProgress = { [weak self] p in Task { @MainActor in self?.progress = p } }
        task = Task {
            do {
                let r = try await pipeline.run(url)
                for m in r.media where m.savedToPhotos { try? FileManager.default.removeItem(at: m.file) }
                let n = r.media.filter(\.savedToPhotos).count
                phase = .done
                progress = 1
                status = n == 1 ? (r.media.first?.kind == .video ? "Video saved to Photos" : "Photo saved to Photos") : "\(n) items saved to Photos"
                detail = r.failures > 0 ? "\(r.failures) item(s) couldn't be saved" : ""
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                close()
            } catch is CancellationError {
                close()
            } catch let e as PhotoSaver.SaveError {
                if case .denied = e { handOff() } else { failed(e) }
            } catch {
                failed(error)
            }
        }
    }

    private func failed(_ error: Error) {
        phase = .failed
        status = "Couldn't save it here"
        detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    func handOff() {
        guard let link else { return }
        status = "Opening SaveIt…"
        phase = .working
        progress = nil
        UIPasteboard.general.url = link  // backup: the app also offers copied links
        openApp(LinkDetector.deepLink(for: link, quality: AppSettings.shared.quality))
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            close()
        }
    }

    func cancel() {
        task?.cancel()
        close()
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    private let accent = Color(red: 0.18, green: 0.48, blue: 1.0)

    var body: some View {
        VStack {
            Spacer()
            VStack(spacing: 14) {
                HStack {
                    Label("SaveIt", systemImage: "arrow.down.circle.fill").font(.headline).foregroundStyle(accent)
                    Spacer()
                    Button(model.phase == .done ? "Done" : "Cancel") { model.cancel() }.font(.subheadline.weight(.semibold))
                }
                ZStack {
                    Circle().fill(iconColor.opacity(0.14)).frame(width: 64, height: 64)
                    Image(systemName: icon).font(.system(size: 28, weight: .bold)).foregroundStyle(iconColor)
                }
                Text(model.status).font(.headline).multilineTextAlignment(.center)
                if !model.detail.isEmpty {
                    Text(model.detail).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if model.phase == .working || model.phase == .starting {
                    if let p = model.progress { ProgressView(value: min(max(p, 0), 1)).tint(accent) }
                    else { ProgressView().progressViewStyle(.linear).tint(accent) }
                }
                if let link = model.link {
                    Text(link.host ?? link.absoluteString).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
                if model.phase == .failed, model.link != nil {
                    Button { model.handOff() } label: {
                        Text("Open in SaveIt").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                            .foregroundStyle(.white).background(accent, in: Capsule())
                    }.buttonStyle(.plain)
                }
                Toggle("Always open the SaveIt app", isOn: $model.alwaysOpenApp).font(.footnote).tint(accent)
            }
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(12)
        }
    }

    private var icon: String {
        switch model.phase {
        case .done: return "checkmark"
        case .failed: return "exclamationmark"
        default: return "arrow.down"
        }
    }

    private var iconColor: Color {
        switch model.phase {
        case .done: return .green
        case .failed: return .orange
        default: return accent
        }
    }
}

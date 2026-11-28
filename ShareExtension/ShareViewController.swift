import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// Share-sheet extension: grabs the shared link, starts the download, closes itself within a few seconds and
/// finishes in the background. Long YouTube videos and Instagram stories are handed to the main app with saveit://dl?url=...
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

/// Keeps the extension process running after the sheet is dismissed (ProcessInfo.performExpiringActivity).
/// iOS gives roughly 30 s; when it takes that away, `onExpire` runs.
final class ActivityHold: @unchecked Sendable {
    private let sem = DispatchSemaphore(value: 0)
    private var ended = false
    private let lock = NSLock()

    func begin(onExpire: @escaping @Sendable () -> Void) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: "SaveIt is saving a download") { [self] expired in
            if expired {
                onExpire()
                sem.signal()
            } else {
                sem.wait()      // holding the block open is what keeps the process alive
            }
        }
    }

    func end() {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return }
        ended = true
        sem.signal()
    }
}

/// How sharing works now:
///  1. the link is looked up (a few seconds) and the download starts inside this process,
///  2. the sheet closes by itself ~1 s after the download starts (hard limit 6 s),
///  3. the process is kept alive with an expiring activity (about 30 s from iOS) to finish, save to Photos and notify,
///  4. if iOS takes that time away first, the download is cancelled and a "Tap to finish saving" notification
///     hands the link to the main app, which has the durable background queue.
@MainActor
final class ShareModel: ObservableObject {
    enum Phase: Equatable { case starting, working, background, done, failed }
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
    private let hold = ActivityHold()
    private var sheetClosed = false
    private var finished = false
    private var closeScheduled = false
    private let notificationID = UUID().uuidString

    func begin(with url: URL?) {
        guard let url else {
            phase = .failed
            status = "No link found"
            detail = "Share a post's link (Share › More › SaveIt), or copy it and paste it in the app."
            return
        }
        link = url
        let platform = LinkDetector.platform(of: url)
        // Long YouTube videos need a big download + merge: the app's background session does that.
        // Instagram stories need the user's own sign-in, which only the main app holds.
        if alwaysOpenApp || (platform == .youtube && !LinkDetector.isYouTubeShort(url)) || StoryLink.parse(url)?.isInstagram == true {
            handOff()
            return
        }
        phase = .working
        hold.begin { [weak self] in Task { @MainActor in self?.activityExpired() } }
        scheduleBackgroundClose(after: 6)   // never keep the sheet up longer than this
        let pipeline = SavePipeline(config: AppSettings.shared.resolverConfig(), downloader: Downloader(background: false), settings: AppSettings.shared)
        pipeline.onStatus = { [weak self] s in
            Task { @MainActor in
                guard let self else { return }
                self.status = s
                if s.hasPrefix("Downloading") { self.scheduleBackgroundClose(after: 1.0) }
            }
        }
        pipeline.onProgress = { [weak self] p in Task { @MainActor in self?.progress = p } }
        task = Task {
            do {
                let r = try await pipeline.run(url)
                let saved = r.media.filter(\.savedToPhotos)
                var thumb: Data?
                if let first = saved.first { thumb = await Thumbnailer.make(from: first.file, kind: first.kind) }
                for m in r.media where m.savedToPhotos { try? FileManager.default.removeItem(at: m.file) }
                finished = true
                hold.end()
                let n = saved.count
                let name = platform == .other ? (url.host ?? "the web") : platform.displayName
                if sheetClosed {
                    let what = n == 1 ? (saved.first?.kind == .video ? "Video" : "Photo") + " from \(name)" : "\(n) items from \(name)"
                    await Notifier.saved(title: "Saved to Photos", body: what + (r.failures > 0 ? " (\(r.failures) couldn't be saved)" : ""),
                                         thumbnail: thumb, id: notificationID)
                } else {
                    phase = .done
                    progress = 1
                    status = n == 1 ? (saved.first?.kind == .video ? "Video saved to Photos" : "Photo saved to Photos") : "\(n) items saved to Photos"
                    detail = r.failures > 0 ? "\(r.failures) item(s) couldn't be saved" : ""
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    try? await Task.sleep(nanoseconds: 1_300_000_000)
                    close()
                }
            } catch is CancellationError {
                hold.end()
                if !sheetClosed { close() }
            } catch let e as PhotoSaver.SaveError {
                if case .denied = e, !sheetClosed { hold.end(); handOff() } else { failed(e) }
            } catch {
                failed(error)
            }
        }
    }

    /// Closes the sheet while the download keeps going in this process.
    private func scheduleBackgroundClose(after seconds: Double) {
        guard !closeScheduled || seconds <= 1.0 else { return }
        closeScheduled = true
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard phase == .working, !finished, !sheetClosed else { return }
            phase = .background
            status = "Saving in the background"
            detail = "Keep using your app. You'll get a notification when it's in Photos."
            progress = nil
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !sheetClosed else { return }
            sheetClosed = true
            close()
        }
    }

    private func failed(_ error: Error) {
        finished = true
        hold.end()
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if sheetClosed, let link {
            Task { await Notifier.failed(link: link, message: message, id: notificationID) }
            return
        }
        phase = .failed
        status = "Couldn't save it here"
        detail = message
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    /// iOS took the extra background time away before the download finished.
    private func activityExpired() {
        guard !finished else { return }
        finished = true
        task?.cancel()
        if sheetClosed, let link {
            Task { await Notifier.needsApp(link: link, id: notificationID) }
        }
    }

    func handOff() {
        guard let link else { return }
        status = "Opening SaveIt…"
        phase = .working
        progress = nil
        UIPasteboard.general.url = link  // backup: the app also offers copied links
        openApp(LinkDetector.deepLink(for: link, quality: AppSettings.shared.quality))
        sheetClosed = true
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            close()
        }
    }

    /// "Done" while it's saving in the background: close the sheet, leave the download running.
    func closeKeepingWork() {
        sheetClosed = true
        close()
    }

    func cancel() {
        task?.cancel()
        hold.end()
        sheetClosed = true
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
                    Button(model.phase == .done || model.phase == .background ? "Done" : "Cancel") {
                        if model.phase == .done || model.phase == .background { model.closeKeepingWork() } else { model.cancel() }
                    }.font(.subheadline.weight(.semibold))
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
        case .background: return "arrow.down.circle"
        case .failed: return "exclamationmark"
        default: return "arrow.down"
        }
    }

    private var iconColor: Color {
        switch model.phase {
        case .done: return .green
        case .background: return accent
        case .failed: return .orange
        default: return accent
        }
    }
}

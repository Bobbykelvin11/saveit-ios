import Foundation

/// One saved file.
struct SavedMedia {
    var kind: MediaKind
    /// Local copy (temp). Callers make thumbnails from it, then delete it.
    var file: URL
    var savedToPhotos: Bool
}

struct PipelineResult {
    var title: String?
    var platform: Platform
    var source: String
    var media: [SavedMedia]
    var failures: Int
}

/// Link -> resolve -> download (all carousel items) -> merge audio if needed -> save to Photos.
final class SavePipeline {
    let resolver: Resolver
    let downloader: Downloader
    var onStatus: (String) -> Void = { _ in }
    /// 0...1, or nil when the size is unknown.
    var onProgress: (Double?) -> Void = { _ in }

    init(config: ResolverConfig, downloader: Downloader, settings: AppSettings? = nil) {
        resolver = Resolver(config: config)
        resolver.renderPage = { url in await WebRenderer.html(for: url) }
        resolver.storyClient = StoryClient(instagramCookies: InstagramSession.cookieHeader())
        if let settings { resolver.onCobaltSuccess = { settings.promote($0) } }
        self.downloader = downloader
    }

    /// Saves already-resolved items (the Stories tab). Every item is tried; failures are counted, not fatal.
    func run(resolved r: ResolveResult, platform: Platform) async throws -> PipelineResult {
        onStatus("Asking for permission…")
        try await PhotoSaver.ensureAccess()
        let media = try await downloadAndSave(r, retryable: false)
        guard media.contains(where: \.savedToPhotos) else { throw ResolveError.server("Nothing could be saved.") }
        return PipelineResult(title: r.title, platform: platform, source: r.source, media: media, failures: r.items.count - media.count)
    }

    func run(_ url: URL) async throws -> PipelineResult {
        let platform = LinkDetector.platform(of: url)
        onStatus("Asking for permission…")
        try await PhotoSaver.ensureAccess()

        var skipped = Set<String>()
        var lastError: Error = ResolveError.nothingFound("no resolver")
        for _ in 0..<3 {
            onStatus("Finding the \(platform == .other ? "media" : platform.displayName + " media")…")
            onProgress(nil)
            let r = try await resolver.resolve(url, skipping: skipped)
            do {
                let media = try await downloadAndSave(r, retryable: true)
                let ok = media.filter(\.savedToPhotos).count
                if ok == 0 && !media.contains(where: { $0.kind == .audio }) { throw ResolveError.server("Nothing could be saved.") }
                return PipelineResult(title: r.title, platform: platform, source: r.source, media: media, failures: r.items.count - media.count)
            } catch let e as DownloadError {
                // The file URL this resolver gave didn't work (expired, IP-locked): try the next resolver.
                lastError = e
                skipped.insert(r.stepName)
                onStatus("Retrying with another server…")
            }
        }
        throw lastError
    }

    private func downloadAndSave(_ r: ResolveResult, retryable: Bool) async throws -> [SavedMedia] {
        var out: [SavedMedia] = []
        let n = r.items.count
        var firstError: Error?
        for (i, item) in r.items.enumerated() {
            let label = n > 1 ? " \(i + 1) of \(n)" : ""
            onStatus("Downloading\(label)…")
            do {
                let share = 1.0 / Double(n)
                let base = Double(i) * share
                let videoShare = item.needsMerge ? 0.85 : 1.0
                var file = try await downloader.download(item.url, headers: item.headers, kind: item.kind) { done, total in
                    self.onProgress(total > 0 ? base + share * videoShare * Double(done) / Double(total) : (n > 1 ? base : nil))
                }
                if item.needsMerge {
                    if let audio = await downloadAudio(item) {
                        onStatus("Joining video and audio\(label)…")
                        if let merged = try? await Merger.merge(video: file, audio: audio) {
                            try? FileManager.default.removeItem(at: file)
                            file = merged
                        }
                        try? FileManager.default.removeItem(at: audio)
                    }
                }
                let kind: MediaKind = PhotoSaver.isVideoFile(file) ? .video : (item.kind == .audio ? .audio : (file.pathExtension == "gif" ? .gif : .photo))
                if kind == .audio {
                    let kept = try SavePipeline.keepInFiles(file, title: r.title)
                    out.append(SavedMedia(kind: .audio, file: kept, savedToPhotos: false))
                } else {
                    onStatus("Saving to Photos\(label)…")
                    let saved = try await PhotoSaver.save(file)
                    out.append(SavedMedia(kind: kind, file: saved, savedToPhotos: true))
                }
                onProgress(Double(i + 1) / Double(n))
            } catch let e as DownloadError where i == 0 && retryable {
                throw e   // first file failed: let run() try another resolver
            } catch {
                firstError = firstError ?? error
            }
        }
        if out.isEmpty, let e = firstError { throw e }
        return out
    }

    private func downloadAudio(_ item: MediaItem) async -> URL? {
        for candidate in [item.audioURL].compactMap({ $0 }) + item.audioFallbacks {
            if let f = try? await downloader.download(candidate, headers: item.headers, kind: .audio, progress: { _, _ in }) {
                return f
            }
        }
        return nil
    }

    /// Audio-only results (SoundCloud etc.) can't go in Photos: keep them in the app's Files folder.
    static func keepInFiles(_ file: URL, title: String?) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let safe = (title ?? "audio").components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined().prefix(60)
        let dest = docs.appendingPathComponent("\(safe)-\(Int(Date().timeIntervalSince1970)).\(file.pathExtension)")
        try FileManager.default.copyItem(at: file, to: dest)
        return dest
    }
}

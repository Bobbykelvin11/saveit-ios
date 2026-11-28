import Foundation
import SwiftUI
import UIKit

struct Job: Identifiable, Equatable {
    enum State: Equatable { case working, done, failed }
    let id = UUID()
    var url: URL
    var platform: Platform
    var status: String = "Starting…"
    var progress: Double? = nil
    var state: State = .working
    var resultText: String = ""
}

/// Runs downloads in the app (background URLSession, so big files keep going if you switch apps).
@MainActor
final class DownloadManager: ObservableObject {
    @Published var jobs: [Job] = []
    let history = HistoryStore()
    private var tasks: [UUID: Task<Void, Never>] = [:]

    var isBusy: Bool { jobs.contains { $0.state == .working } }

    func start(_ url: URL, quality: Quality? = nil) {
        // ignore a duplicate tap while the same link is still running
        if jobs.contains(where: { $0.url == url && $0.state == .working }) { return }
        let job = Job(url: url, platform: LinkDetector.platform(of: url))
        jobs.insert(job, at: 0)
        let id = job.id
        let settings = AppSettings.shared
        let pipeline = SavePipeline(config: settings.resolverConfig(quality: quality), downloader: Downloader.app, settings: settings)
        pipeline.onStatus = { [weak self] s in Task { @MainActor in self?.update(id) { $0.status = s } } }
        pipeline.onProgress = { [weak self] p in Task { @MainActor in self?.update(id) { $0.progress = p } } }

        tasks[id] = Task { [weak self] in
            let bg = BackgroundTaskBox()
            bg.begin()
            defer { bg.end() }
            do {
                let result = try await pipeline.run(url)
                await self?.finish(id, url: url, result: result)
            } catch {
                self?.fail(id, error)
            }
        }
    }

    /// Queues already-resolved story items (Stories tab) through the same save pipeline and job list.
    func startStories(_ items: [MediaItem], title: String, platform: Platform, source: URL) {
        guard !items.isEmpty else { return }
        var job = Job(url: source, platform: platform)
        job.status = "Preparing \(items.count) item\(items.count == 1 ? "" : "s")…"
        jobs.insert(job, at: 0)
        let id = job.id
        let settings = AppSettings.shared
        let pipeline = SavePipeline(config: settings.resolverConfig(), downloader: Downloader.app, settings: settings)
        pipeline.onStatus = { [weak self] s in Task { @MainActor in self?.update(id) { $0.status = s } } }
        pipeline.onProgress = { [weak self] p in Task { @MainActor in self?.update(id) { $0.progress = p } } }
        let resolved = ResolveResult(items: items, title: title, source: "\(platform.displayName) story")
        tasks[id] = Task { [weak self] in
            let bg = BackgroundTaskBox()
            bg.begin()
            defer { bg.end() }
            do {
                let result = try await pipeline.run(resolved: resolved, platform: platform)
                await self?.finish(id, url: source, result: result)
            } catch {
                self?.fail(id, error)
            }
        }
    }

    func cancel(_ job: Job) {
        tasks[job.id]?.cancel()
        tasks[job.id] = nil
        jobs.removeAll { $0.id == job.id }
    }

    func dismiss(_ job: Job) {
        jobs.removeAll { $0.id == job.id }
    }

    private func update(_ id: UUID, _ change: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    private func finish(_ id: UUID, url: URL, result: PipelineResult) async {
        var thumbName: String?
        if let first = result.media.first, let data = await HistoryStore.makeThumbnail(from: first.file, kind: first.kind) {
            thumbName = history.saveThumb(data)
        }
        let saved = result.media.filter(\.savedToPhotos)
        let audio = result.media.first { $0.kind == .audio }
        let kind: MediaKind = saved.first?.kind ?? audio?.kind ?? .video
        // the copies are in Photos now; free the space
        for m in result.media where m.savedToPhotos { try? FileManager.default.removeItem(at: m.file) }

        history.add(HistoryItem(sourceURL: url, platform: result.platform, title: result.title, kind: kind, count: result.media.count,
                                date: Date(), thumbName: thumbName, resolver: result.source, audioFile: audio?.file.lastPathComponent))
        let what = saved.count == 1 ? (kind == .video ? "Video" : "Photo") : "\(saved.count) items"
        update(id) {
            $0.state = .done
            $0.progress = 1
            $0.status = audio != nil && saved.isEmpty ? "Audio saved in Files › SaveIt" : "\(what) saved to Photos"
            $0.resultText = result.failures > 0 ? "\(result.failures) item(s) couldn't be saved" : "via \(result.source)"
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        // clear finished rows after a moment
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        jobs.removeAll { $0.id == id && $0.state == .done }
    }

    private func fail(_ id: UUID, _ error: Error) {
        update(id) {
            $0.state = .failed
            $0.status = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            $0.progress = nil
        }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}

/// Keeps the app alive ~30 s after you leave it so a running save can finish.
@MainActor
final class BackgroundTaskBox {
    private var id: UIBackgroundTaskIdentifier = .invalid

    func begin() {
        id = UIApplication.shared.beginBackgroundTask(withName: "SaveIt download") { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

import Foundation
import SwiftUI
import Combine

/// What the UI shows for one queue entry.
struct Job: Identifiable, Equatable {
    enum State: Equatable { case queued, working, done, failed }
    let id: UUID
    var url: URL
    var platform: Platform
    var status: String
    var progress: Double? = nil
    var state: State
    var resultText: String = ""
}

/// Thin UI layer over the durable JobEngine (queue, background session, notifications).
@MainActor
final class DownloadManager: ObservableObject {
    private let engine = JobEngine.shared
    var history: HistoryStore { engine.history }
    @Published private(set) var jobs: [Job] = []
    private var bag = Set<AnyCancellable>()

    init() {
        engine.start()
        engine.$jobs.combineLatest(engine.$progress)
            .sink { [weak self] list, progress in self?.rebuild(list, progress) }
            .store(in: &bag)
        // keeps the "Retrying in 10s" countdown ticking
        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self, self.engine.jobs.contains(where: { $0.stage == .queued && $0.nextAttempt != nil }) else { return }
                self.rebuild(self.engine.jobs, self.engine.progress)
            }
            .store(in: &bag)
    }

    var isBusy: Bool { jobs.contains { $0.state == .working || $0.state == .queued } }

    private func rebuild(_ list: [QueueJob], _ progress: [UUID: Double]) {
        let now = Date()
        jobs = list.map { j in
            let state: Job.State
            switch j.stage {
            case .queued: state = .queued
            case .resolving, .downloading, .saving: state = .working
            case .done: state = .done
            case .failed: state = .failed
            }
            return Job(id: j.id, url: j.url, platform: j.platform, status: j.statusText(now: now),
                       progress: j.stage == .resolving ? nil : progress[j.id], state: state,
                       resultText: j.stage == .done ? (j.failedCount > 0 ? "\(j.failedCount) item(s) couldn't be saved" : "via \(j.source ?? "SaveIt")") : "")
        }
    }

    func start(_ url: URL, quality: Quality? = nil) {
        engine.enqueue(url, origin: .app, quality: quality)
    }

    /// Queues already-resolved story items (Stories tab) through the same durable queue.
    func startStories(_ items: [MediaItem], title: String, platform: Platform, source: URL) {
        engine.enqueueStories(items, title: title, platform: platform, source: source)
    }

    func retry(_ job: Job) { engine.retry(job.id) }
    func cancel(_ job: Job) { engine.cancel(job.id) }
    func dismiss(_ job: Job) { engine.cancel(job.id) }
}

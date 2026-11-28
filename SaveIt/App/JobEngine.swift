import Foundation
import UIKit
import Photos
import BackgroundTasks

/// Keeps the app alive ~30 s after you leave it so a lookup or a merge can finish.
@MainActor
final class BackgroundTaskBox {
    private var id: UIBackgroundTaskIdentifier = .invalid

    func begin(_ name: String = "SaveIt work") {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// The durable download engine.
///
/// Every link becomes a `QueueJob` in a JSON file. A job goes: look up the real file URLs (resolve) -> download
/// them in ONE background URLSession (the system keeps going while SaveIt is suspended and relaunches the app to
/// deliver results) -> merge audio/video -> save to Photos -> notify. State lives in the queue file, not in memory,
/// so a relaunch by iOS (handleEventsForBackgroundURLSession) can finish the job without any UI.
@MainActor
final class JobEngine: ObservableObject {
    static let shared = JobEngine()
    static let bgTaskID = "com.bobbymedia.saveit.queue"

    @Published private(set) var jobs: [QueueJob] = []
    @Published private(set) var progress: [UUID: Double] = [:]
    let history = HistoryStore()
    let queue: JobQueue

    private let session = DurableSession(identifier: Downloader.backgroundID)
    private var started = false
    private var busy: Set<UUID> = []
    private var finalizing: Set<UUID> = []
    private var inflight: [PartKey: (written: Int64, expected: Int64)] = [:]
    private var lastRefresh = Date.distantPast
    private var wakeTask: Task<Void, Never>?
    private var lastBGSchedule = Date.distantPast
    private var eventsCompletion: (() -> Void)?
    private var eventsFinished = false

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        queue = JobQueue(fileURL: base.appendingPathComponent("SaveItQueue", isDirectory: true).appendingPathComponent("queue.json"))
        jobs = queue.jobs.sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: lifecycle

    /// Idempotent. Called from the app delegate at launch (also for background launches) and by anything that enqueues.
    func start() {
        guard !started else { return }
        started = true
        session.onFinished = { f in Task { @MainActor in JobEngine.shared.partFinished(f) } }
        session.onProgress = { key, written, expected in Task { @MainActor in JobEngine.shared.noteProgress(key, written, expected) } }
        session.onEventsFinished = { Task { @MainActor in JobEngine.shared.sessionEventsFinished() } }
        queue.recoverInterrupted()
        session.activate()          // makes iOS deliver anything that finished while the app was gone
        refresh()
        kick()
        Task {
            // let already-finished background events arrive first, then restart whatever has no live task
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await reattach()
            kick()
        }
    }

    // MARK: public API

    @discardableResult
    func enqueue(_ url: URL, origin: JobOrigin, quality: Quality? = nil) -> UUID? {
        start()
        let (job, _) = queue.enqueue(url: url, origin: origin, quality: quality)
        kick()
        return job.id
    }

    func enqueueStories(_ items: [MediaItem], title: String, platform: Platform, source: URL) {
        guard !items.isEmpty else { return }
        start()
        queue.enqueue(url: source, platform: platform, origin: .story, files: items.map(JobFile.init), title: title)
        kick()
    }

    /// For the Shortcuts action: returns once the job is safely handed to the background session (or failed).
    func enqueueAndAwaitHandoff(_ url: URL, timeout: TimeInterval = 20) async -> QueueJob? {
        guard let id = enqueue(url, origin: .shortcut) else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let j = queue.job(id), j.stage == .downloading || j.stage == .saving || j.isFinal || (j.stage == .queued && j.attempts > 0) { return j }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return queue.job(id)
    }

    func retry(_ id: UUID) {
        queue.retry(id)
        kick()
    }

    func cancel(_ id: UUID) {
        if let job = queue.job(id) { removeFiles(of: job) }
        queue.remove(id)
        Task { await session.cancel(job: id) }
        refresh()
    }

    var hasPendingWork: Bool {
        queue.jobs.contains { !$0.isFinal }
    }

    // MARK: scheduling

    func kick() {
        queue.pruneDone(olderThan: 8)
        let now = Date()
        for job in queue.runnable(now: now) {
            guard !busy.contains(job.id), busy.count < 3 else { continue }
            if job.isReadyToFinalize { finalize(job.id) }
            else if !job.files.isEmpty { beginDownloads(job.id) }
            else { resolve(job.id) }
        }
        refresh()
        scheduleWake()
    }

    private func scheduleWake() {
        wakeTask?.cancel()
        guard let when = queue.nextWake() else { return }
        let delay = max(0.5, when.timeIntervalSinceNow)
        wakeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.kick()
        }
    }

    func refresh() {
        queue.pruneDone(olderThan: 8)
        let list = queue.jobs.sorted { $0.createdAt > $1.createdAt }
        jobs = list
        var p: [UUID: Double] = [:]
        for j in list where !j.isFinal { if let v = fraction(of: j) { p[j.id] = v } }
        progress = p
        lastRefresh = Date()
        scheduleBackgroundTaskIfNeeded()
    }

    private func fraction(of job: QueueJob) -> Double? {
        var parts = 0.0, sum = 0.0
        for (i, f) in job.files.enumerated() {
            for audio in [false, true] {
                guard let part = audio ? f.audio : f.video else { continue }
                parts += 1
                if f.saved || part.status != .pending {
                    sum += 1
                } else if let live = inflight.first(where: { $0.key.job == job.id && $0.key.file == i && $0.key.audio == audio })?.value {
                    if let total = part.rangeTotal, total > 0 {
                        sum += min(1, Double(part.rangeOffset + live.written) / Double(total))
                    } else if live.expected > 0, part.rangeOffset == 0, !RangedDownload.needsRanges(audio ? (f.audioCandidates.first ?? f.item.url) : f.item.url) {
                        sum += min(1, Double(live.written) / Double(live.expected))
                    }
                } else if let total = part.rangeTotal, total > 0 {
                    sum += min(1, Double(part.rangeOffset) / Double(total))
                }
            }
        }
        return parts > 0 ? sum / parts : nil
    }

    private func noteProgress(_ key: PartKey, _ written: Int64, _ expected: Int64) {
        inflight[key] = (written, expected)
        if Date().timeIntervalSince(lastRefresh) > 0.4 { refresh() }
    }

    // MARK: resolve

    private func resolve(_ id: UUID) {
        busy.insert(id)
        queue.update(id) { $0.stage = .resolving; $0.nextAttempt = nil }
        refresh()
        Task {
            let bg = BackgroundTaskBox()
            bg.begin("SaveIt lookup")
            defer { bg.end() }
            do {
                guard let job = queue.job(id) else { busy.remove(id); return }
                try await ensurePhotosAccess()
                let settings = AppSettings.shared
                let resolver = Resolver(config: settings.resolverConfig(quality: job.quality))
                resolver.renderPage = { url in await WebRenderer.html(for: url) }
                resolver.storyClient = StoryClient(instagramCookies: InstagramSession.cookieHeader())
                resolver.onCobaltSuccess = { settings.promote($0) }
                let r = try await resolver.resolve(job.url, skipping: Set(job.skippedSteps))
                guard !r.items.isEmpty else { throw ResolveError.nothingFound("no media") }
                queue.update(id) {
                    $0.title = r.title
                    $0.source = r.source
                    $0.stepName = r.stepName
                    $0.files = r.items.map(JobFile.init)
                    $0.stage = .downloading
                    $0.lastError = nil
                }
                busy.remove(id)
                issueAll(id)
                refresh()
            } catch {
                busy.remove(id)
                failed(id, error, resetFiles: false, skipStep: nil)
            }
            kick()
        }
    }

    private func beginDownloads(_ id: UUID) {
        queue.update(id) { $0.stage = .downloading; $0.nextAttempt = nil }
        issueAll(id)
        refresh()
    }

    // MARK: download parts

    private func issueAll(_ id: UUID) {
        guard let job = queue.job(id) else { return }
        for (i, f) in job.files.enumerated() where !f.saved {
            issue(id, i, audio: false)
            if f.audio != nil { issue(id, i, audio: true) }
        }
    }

    private func issue(_ id: UUID, _ idx: Int, audio: Bool) {
        guard let job = queue.job(id), job.files.indices.contains(idx) else { return }
        let f = job.files[idx]
        guard let part = audio ? f.audio : f.video, part.status == .pending else { return }
        let url: URL
        if audio {
            let c = f.audioCandidates
            guard !c.isEmpty else { return }
            url = c[min(part.candidate, c.count - 1)]
        } else {
            url = f.item.url
        }
        let ranged = RangedDownload.needsRanges(url)
        let key = PartKey(job: id, file: idx, audio: audio, offset: ranged ? part.rangeOffset : 0)
        let req = Downloader.makeRequest(url, headers: f.item.headers, range: ranged ? RangedDownload.header(offset: part.rangeOffset) : nil)
        session.start(key, request: req)
    }

    /// A background task finished (possibly while the app was suspended and relaunched just for this).
    private func partFinished(_ f: DurableSession.Finished) {
        let key = f.key
        inflight[key] = nil
        func discard() { if let file = f.file { try? FileManager.default.removeItem(at: file) } }
        guard let job = queue.job(key.job), job.files.indices.contains(key.file) else { discard(); return }
        let file = job.files[key.file]
        guard let part = key.audio ? file.audio : file.video, part.status == .pending else { discard(); return }
        let url: URL = key.audio ? (file.audioCandidates.isEmpty ? file.item.url : file.audioCandidates[min(part.candidate, file.audioCandidates.count - 1)]) : file.item.url
        let ranged = RangedDownload.needsRanges(url)
        if ranged && key.offset != part.rangeOffset { discard(); return }   // stale chunk from a duplicate task

        if let error = f.error {
            discard()
            if (error as? URLError)?.code == .cancelled { return }
            partFailed(key, error.localizedDescription)
            return
        }
        guard let raw = f.file, let resp = f.response else { partFailed(key, DownloadError.empty.errorDescription ?? "Empty download"); return }
        guard (200..<300).contains(resp.statusCode) else {
            discard()
            partFailed(key, DownloadError.http(resp.statusCode).errorDescription ?? "HTTP \(resp.statusCode)")
            return
        }
        let kind: MediaKind = key.audio ? .audio : file.item.kind
        let dir = Downloader.durableDir()
        do {
            if ranged {
                let partURL = dir.appendingPathComponent("\(key.job.uuidString)-\(key.file)-\(key.audio ? "a" : "v").part")
                let size = ((try? FileManager.default.attributesOfItem(atPath: raw.path))?[.size] as? NSNumber)?.int64Value ?? 0
                let next = RangedDownload.next(status: resp.statusCode, bytesReceived: size, previousOffset: part.rangeOffset,
                                               contentRange: resp.value(forHTTPHeaderField: "Content-Range"))
                if next == .failed { discard(); partFailed(key, DownloadError.http(resp.statusCode).errorDescription ?? "Bad range response"); return }
                // a plain 200 restarts the file; otherwise append the chunk
                if resp.statusCode == 200 || part.rangeOffset == 0 { try? FileManager.default.removeItem(at: partURL) }
                if !FileManager.default.fileExists(atPath: partURL.path) { FileManager.default.createFile(atPath: partURL.path, contents: nil) }
                let handle = try FileHandle(forWritingTo: partURL)
                try handle.seekToEnd()
                try handle.write(contentsOf: try Data(contentsOf: raw, options: .mappedIfSafe))
                try handle.close()
                try? FileManager.default.removeItem(at: raw)
                switch next {
                case .more(let offset, let total):
                    queue.update(key.job) { j in
                        if key.audio { j.files[key.file].audio?.rangeOffset = offset; j.files[key.file].audio?.rangeTotal = total }
                        else { j.files[key.file].video.rangeOffset = offset; j.files[key.file].video.rangeTotal = total }
                    }
                    issue(key.job, key.file, audio: key.audio)
                    refresh()
                    return
                case .finished, .failed:
                    let final = try Downloader.finalizeFile(raw: partURL, contentType: resp.value(forHTTPHeaderField: "Content-Type"), url: url, kind: kind, into: dir)
                    partDone(key, final.lastPathComponent)
                }
            } else {
                let final = try Downloader.finalizeFile(raw: raw, contentType: resp.value(forHTTPHeaderField: "Content-Type"), url: url, kind: kind, into: dir)
                partDone(key, final.lastPathComponent)
            }
        } catch {
            discard()
            partFailed(key, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func partDone(_ key: PartKey, _ name: String) {
        queue.update(key.job) { j in
            if key.audio { j.files[key.file].audio?.status = .done; j.files[key.file].audio?.file = name }
            else { j.files[key.file].video.status = .done; j.files[key.file].video.file = name }
        }
        advance(key.job)
    }

    private func partFailed(_ key: PartKey, _ message: String) {
        if key.audio, let job = queue.job(key.job), let part = job.files[key.file].audio {
            // try the next audio URL (Reddit uses several naming schemes) before giving up on audio
            if part.candidate + 1 < job.files[key.file].audioCandidates.count {
                queue.update(key.job) {
                    $0.files[key.file].audio?.candidate += 1
                    $0.files[key.file].audio?.rangeOffset = 0
                    $0.files[key.file].audio?.rangeTotal = nil
                }
                issue(key.job, key.file, audio: true)
                return
            }
        }
        queue.update(key.job) { j in
            if key.audio { j.files[key.file].audio?.status = .failed; j.files[key.file].audio?.error = message }
            else { j.files[key.file].video.status = .failed; j.files[key.file].video.error = message }
        }
        advance(key.job)
    }

    private func advance(_ id: UUID) {
        refresh()
        guard let job = queue.job(id), job.isReadyToFinalize else { return }
        finalize(id)
    }

    // MARK: finalize (merge, save to Photos, notify)

    private func finalize(_ id: UUID) {
        guard !finalizing.contains(id) else { return }
        finalizing.insert(id)
        busy.insert(id)
        queue.update(id) { $0.stage = .saving; $0.nextAttempt = nil }
        refresh()
        Task {
            let bg = BackgroundTaskBox()
            bg.begin("SaveIt save")
            await doFinalize(id)
            bg.end()
            finalizing.remove(id)
            busy.remove(id)
            refresh()
            kick()
            maybeCompleteEvents()
        }
    }

    private func doFinalize(_ id: UUID) async {
        guard let job0 = queue.job(id) else { return }
        let dir = Downloader.durableDir()
        var firstSaveError: Error?
        var thumbSource: (URL, MediaKind)?
        var downloadedAny = false
        var downloadError: String?
        do {
            try await ensurePhotosAccess()
            for idx in job0.files.indices {
                guard let f = queue.job(id)?.files[idx], !f.saved else { continue }
                guard f.video.status == .done, let name = f.video.file else {
                    downloadError = downloadError ?? f.video.error
                    continue
                }
                downloadedAny = true
                var file = dir.appendingPathComponent(name)
                if let a = f.audio, a.status == .done, let an = a.file {
                    let audioURL = dir.appendingPathComponent(an)
                    if let merged = try? await Merger.merge(video: file, audio: audioURL) {
                        let moved = dir.appendingPathComponent(merged.lastPathComponent)
                        if merged != moved { try? FileManager.default.moveItem(at: merged, to: moved) }
                        try? FileManager.default.removeItem(at: file)
                        file = FileManager.default.fileExists(atPath: moved.path) ? moved : merged
                    }
                    try? FileManager.default.removeItem(at: audioURL)
                    let newName = file.lastPathComponent
                    queue.update(id) { $0.files[idx].video.file = newName; $0.files[idx].audio = nil }
                }
                let kind: MediaKind = PhotoSaver.isVideoFile(file) ? .video : (f.item.kind == .audio ? .audio : (file.pathExtension == "gif" ? .gif : .photo))
                do {
                    if kind == .audio {
                        let kept = try SavePipeline.keepInFiles(file, title: queue.job(id)?.title)
                        try? FileManager.default.removeItem(at: file)
                        queue.update(id) { $0.files[idx].saved = true; $0.files[idx].savedKind = .audio; $0.files[idx].keptName = kept.lastPathComponent }
                    } else {
                        let savedFile = try await PhotoSaver.save(file)
                        if thumbSource == nil { thumbSource = (savedFile, kind) }
                        queue.update(id) { $0.files[idx].saved = true; $0.files[idx].savedKind = kind }
                        if savedFile != file { try? FileManager.default.removeItem(at: file) }
                    }
                } catch {
                    firstSaveError = firstSaveError ?? error
                }
            }
        } catch {
            firstSaveError = error
        }

        guard let job = queue.job(id) else { return }
        let savedFiles = job.files.filter(\.saved)
        if savedFiles.isEmpty {
            let err = firstSaveError
            let message = err.map { ($0 as? LocalizedError)?.errorDescription ?? $0.localizedDescription } ?? downloadError ?? "Nothing could be saved."
            if let e = err as? PhotoSaver.SaveError, case .denied = e {
                failed(id, e, resetFiles: false, skipStep: nil)
            } else if err != nil || downloadedAny {
                // downloaded fine but saving/merging failed: keep the files and just try saving again later
                failedWith(id, message, retryable: true, resetFiles: false, skipStep: nil)
            } else {
                // every download failed (expired or blocked URL): start over, with another resolver
                removeFiles(of: job)
                failedWith(id, message, retryable: true, resetFiles: true, skipStep: job.preResolved ? nil : job.stepName)
            }
            return
        }

        // success (at least one item is in Photos)
        var thumb: Data?
        if let (url, kind) = thumbSource { thumb = await HistoryStore.makeThumbnail(from: url, kind: kind) }
        var thumbName: String?
        if let thumb { thumbName = history.saveThumb(thumb) }
        if let (url, _) = thumbSource { try? FileManager.default.removeItem(at: url) }
        removeFiles(of: job)

        let kept = savedFiles.first { $0.savedKind == .audio }
        let photoItems = savedFiles.filter { $0.savedKind != .audio }
        let kind: MediaKind = photoItems.first?.savedKind ?? kept?.savedKind ?? .video
        let failedCount = job.files.count - savedFiles.count
        history.add(HistoryItem(sourceURL: job.url, platform: job.platform, title: job.title, kind: kind, count: savedFiles.count,
                                date: Date(), thumbName: thumbName, resolver: job.source ?? "", audioFile: kept?.keptName))
        queue.complete(id, saved: savedFiles.count, failed: failedCount)
        UINotificationFeedbackGenerator().notificationOccurred(.success)

        let what: String
        if photoItems.isEmpty { what = "Audio saved in Files › SaveIt" }
        else if photoItems.count == 1 { what = (kind == .video ? "Video" : "Photo") + " from \(job.platform == .other ? (job.url.host ?? "the web") : job.platform.displayName)" }
        else { what = "\(photoItems.count) items from \(job.platform == .other ? (job.url.host ?? "the web") : job.platform.displayName)" }
        await Notifier.saved(title: photoItems.isEmpty ? "Saved" : "Saved to Photos", body: what + (failedCount > 0 ? " (\(failedCount) couldn't be saved)" : ""),
                             thumbnail: thumb, id: id.uuidString)
    }

    // MARK: failure handling

    private func failed(_ id: UUID, _ error: Error, resetFiles: Bool, skipStep: String?) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        failedWith(id, message, retryable: isRetryable(error), resetFiles: resetFiles, skipStep: skipStep)
    }

    private func failedWith(_ id: UUID, _ message: String, retryable: Bool, resetFiles: Bool, skipStep: String?) {
        let stage = queue.fail(id, message: message, retryable: retryable, resetFiles: resetFiles, skipStep: skipStep)
        refresh()
        if stage == .failed, let job = queue.job(id) {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            Task { await Notifier.failed(link: job.url, message: message, id: id.uuidString) }
        } else {
            scheduleWake()
        }
    }

    private func isRetryable(_ error: Error) -> Bool {
        if let e = error as? PhotoSaver.SaveError { if case .denied = e { return false }; return true }
        if let e = error as? StoryError { switch e { case .rateLimited, .failed: return true; default: return false } }
        if let e = error as? ResolveError { switch e { case .noLink, .unsupported: return false; default: return true } }
        if error is CancellationError { return false }
        return true
    }

    private func removeFiles(of job: QueueJob) {
        let dir = Downloader.durableDir()
        for f in job.files {
            for name in [f.video.file, f.audio?.file].compactMap({ $0 }) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        }
        for i in job.files.indices {
            for r in ["v", "a"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(job.id.uuidString)-\(i)-\(r).part")) }
        }
    }

    private func ensurePhotosAccess() async throws {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited: return
        case .notDetermined:
            if UIApplication.shared.applicationState == .active { try await PhotoSaver.ensureAccess() }
            else { throw PhotoSaver.SaveError.denied }
        default: throw PhotoSaver.SaveError.denied
        }
    }

    // MARK: restart after relaunch

    private func reattach() async {
        let live = await session.liveKeys()
        for job in queue.jobs where job.stage == .downloading {
            if job.isReadyToFinalize { finalize(job.id); continue }
            for (i, f) in job.files.enumerated() where !f.saved {
                for audio in [false, true] {
                    guard let part = audio ? f.audio : f.video, part.status == .pending else { continue }
                    if !live.contains(where: { $0.job == job.id && $0.file == i && $0.audio == audio }) { issue(job.id, i, audio: audio) }
                }
            }
        }
    }

    // MARK: iOS background hooks

    /// AppDelegate.handleEventsForBackgroundURLSession. The completion handler must be called when we're done,
    /// otherwise iOS thinks we're still busy; calling it too early would suspend us in the middle of saving to Photos.
    func handleBackgroundEvents(completion: @escaping () -> Void) {
        start()
        eventsCompletion = completion
        eventsFinished = false
        Task {
            try? await Task.sleep(nanoseconds: 25_000_000_000)   // never hold iOS longer than its ~30 s budget
            flushEventsCompletion()
        }
    }

    private func sessionEventsFinished() {
        eventsFinished = true
        maybeCompleteEvents()
    }

    private func maybeCompleteEvents() {
        guard eventsFinished, finalizing.isEmpty else { return }
        flushEventsCompletion()
    }

    private func flushEventsCompletion() {
        let c = eventsCompletion
        eventsCompletion = nil
        c?()
    }

    func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.bgTaskID, using: nil) { task in
            Task { @MainActor in JobEngine.shared.runBackgroundTask(task) }
        }
    }

    private func scheduleBackgroundTaskIfNeeded() {
        guard hasPendingWork, Date().timeIntervalSince(lastBGSchedule) > 30 else { return }
        lastBGSchedule = Date()
        let req = BGProcessingTaskRequest(identifier: Self.bgTaskID)
        req.requiresNetworkConnectivity = true
        req.requiresExternalPower = false
        req.earliestBeginDate = queue.nextWake() ?? Date(timeIntervalSinceNow: 60)
        try? BGTaskScheduler.shared.submit(req)
    }

    /// iOS gave us a window (BGProcessingTask) to push the queue forward: retries that were due, saving, lookups.
    private func runBackgroundTask(_ task: BGTask) {
        var expired = false
        task.expirationHandler = { expired = true }
        start()
        kick()
        Task {
            while !expired && !busy.isEmpty { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            task.setTaskCompleted(success: !expired)
            lastBGSchedule = .distantPast
            refresh()
        }
    }
}

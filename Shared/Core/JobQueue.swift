import Foundation

// MARK: - persistent download queue (pure Swift, unit-tested)

public enum JobOrigin: String, Codable, Sendable {
    case app, share, shortcut, notification, story, clipboard
}

public enum JobStage: String, Codable, Sendable {
    /// Waiting to start (or waiting for its retry time).
    case queued
    /// Looking up the real media URLs.
    case resolving
    /// Files are downloading (in the iOS background session) or already downloaded and waiting to be saved.
    case downloading
    /// Merging / saving to Photos.
    case saving
    case done
    case failed
}

/// One downloadable stream: the video/photo itself, or the separate audio track.
public struct JobPart: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case pending, done, failed }
    public var status: Status = .pending
    /// File name inside the durable work folder once downloaded.
    public var file: String?
    public var error: String?
    /// For ranged hosts (googlevideo): how many bytes are already in the `.part` file.
    public var rangeOffset: Int64 = 0
    public var rangeTotal: Int64?
    /// Which audio fallback URL is being tried.
    public var candidate: Int = 0
    public init() {}
}

public struct JobFile: Codable, Equatable, Sendable {
    public var item: MediaItem
    public var video = JobPart()
    public var audio: JobPart?
    public var saved = false
    public var savedKind: MediaKind?
    /// Name of the copy kept in Files (audio-only results).
    public var keptName: String?

    public init(item: MediaItem) {
        self.item = item
        self.audio = item.audioURL != nil ? JobPart() : nil
    }

    public var audioCandidates: [URL] { [item.audioURL].compactMap { $0 } + item.audioFallbacks }

    /// Nothing left to download for this file (finished or given up).
    public var isSettled: Bool {
        saved || (video.status != .pending && (audio?.status ?? .done) != .pending)
    }
}

public struct QueueJob: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var url: URL
    public var platform: Platform
    public var origin: JobOrigin
    public var quality: Quality?
    public var createdAt: Date
    public var stage: JobStage = .queued
    public var attempts: Int = 0
    public var nextAttempt: Date?
    public var lastError: String?
    public var title: String?
    public var source: String?
    /// Resolver step that produced the current files (skipped on retry if its URLs didn't download).
    public var stepName: String = ""
    public var skippedSteps: [String] = []
    public var files: [JobFile] = []
    /// Story jobs arrive with their media URLs already known.
    public var preResolved: Bool = false
    public var finishedAt: Date?
    public var savedCount: Int = 0
    public var failedCount: Int = 0

    /// Every file is either saved or finished downloading (or failed): time to merge and save.
    public var isReadyToFinalize: Bool {
        !files.isEmpty && files.allSatisfy(\.isSettled)
    }

    public var isFinal: Bool { stage == .done || stage == .failed }

    public func isRunnable(now: Date) -> Bool {
        stage == .queued && (nextAttempt.map { $0 <= now } ?? true)
    }
}

/// The queue lives in a JSON file so it survives the app being killed or relaunched by iOS.
public final class JobQueue: @unchecked Sendable {
    public static let maxAttempts = 4
    /// Wait before attempt 2, 3, 4.
    public static let backoff: [TimeInterval] = [10, 45, 180]

    private let lock = NSLock()
    private var items: [QueueJob] = []
    private let fileURL: URL?

    /// `fileURL == nil` keeps the queue in memory (tests).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let list = try? JobQueue.decoder.decode([QueueJob].self, from: data) {
            items = list
        }
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    public var jobs: [QueueJob] { locked { items } }

    public func job(_ id: UUID) -> QueueJob? { locked { items.first { $0.id == id } } }

    /// Adds a job. A link that's already waiting or running isn't added twice (stories always are).
    @discardableResult
    public func enqueue(url: URL, platform: Platform? = nil, origin: JobOrigin, quality: Quality? = nil,
                        files: [JobFile] = [], title: String? = nil, now: Date = Date()) -> (job: QueueJob, isNew: Bool) {
        locked {
            if files.isEmpty, let existing = items.first(where: { $0.url == url && !$0.isFinal && !$0.preResolved }) {
                return (existing, false)
            }
            // a failed copy of the same link is replaced by the fresh request
            if files.isEmpty { items.removeAll { $0.url == url && $0.stage == .failed } }
            var job = QueueJob(id: UUID(), url: url, platform: platform ?? LinkDetector.platform(of: url),
                               origin: origin, quality: quality, createdAt: now)
            job.files = files
            job.preResolved = !files.isEmpty
            job.title = title
            items.append(job)
            persist()
            return (job, true)
        }
    }

    public func update(_ id: UUID, _ change: (inout QueueJob) -> Void) {
        locked {
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            change(&items[i])
            persist()
        }
    }

    /// Jobs that can start right now, oldest first.
    public func runnable(now: Date = Date()) -> [QueueJob] {
        locked { items.filter { $0.isRunnable(now: now) }.sorted { $0.createdAt < $1.createdAt } }
    }

    /// When the next delayed retry becomes due.
    public func nextWake(now: Date = Date()) -> Date? {
        locked { items.filter { $0.stage == .queued }.compactMap(\.nextAttempt).filter { $0 > now }.min() }
    }

    /// Records a failed attempt. Retries with backoff while attempts remain and the error is worth retrying.
    /// - Parameters:
    ///   - resetFiles: throw away download progress (the URLs may have expired); story jobs keep their URLs.
    ///   - skipStep: resolver step whose URLs just failed, so the next attempt tries another resolver.
    /// - Returns: the new stage (`.queued` = retry scheduled, `.failed` = gave up).
    @discardableResult
    public func fail(_ id: UUID, message: String, retryable: Bool, resetFiles: Bool = false,
                     skipStep: String? = nil, now: Date = Date()) -> JobStage {
        locked {
            guard let i = items.firstIndex(where: { $0.id == id }) else { return .failed }
            items[i].attempts += 1
            items[i].lastError = message
            if let skipStep, !skipStep.isEmpty, !items[i].skippedSteps.contains(skipStep) { items[i].skippedSteps.append(skipStep) }
            if resetFiles {
                if items[i].preResolved {
                    items[i].files = items[i].files.map { $0.saved ? $0 : JobFile(item: $0.item) }
                } else {
                    items[i].files = []
                }
            }
            if retryable && items[i].attempts < JobQueue.maxAttempts {
                let wait = JobQueue.backoff[min(items[i].attempts - 1, JobQueue.backoff.count - 1)]
                items[i].stage = .queued
                items[i].nextAttempt = now.addingTimeInterval(wait)
            } else {
                items[i].stage = .failed
                items[i].nextAttempt = nil
                items[i].finishedAt = now
            }
            persist()
            return items[i].stage
        }
    }

    public func complete(_ id: UUID, saved: Int, failed: Int, now: Date = Date()) {
        update(id) {
            $0.stage = .done
            $0.savedCount = saved
            $0.failedCount = failed
            $0.lastError = nil
            $0.nextAttempt = nil
            $0.finishedAt = now
        }
    }

    /// "Retry" on a failed job: fresh attempt counter, starts again right away.
    public func retry(_ id: UUID, now: Date = Date()) {
        update(id) {
            guard $0.stage == .failed else { return }
            $0.stage = .queued
            $0.attempts = 0
            $0.nextAttempt = nil
            $0.lastError = nil
            $0.finishedAt = nil
            $0.skippedSteps = []
            if $0.preResolved {
                $0.files = $0.files.map { $0.saved ? $0 : JobFile(item: $0.item) }
            } else {
                $0.files = []
            }
        }
    }

    public func remove(_ id: UUID) {
        locked {
            items.removeAll { $0.id == id }
            persist()
        }
    }

    /// Drops finished jobs older than `age`.
    public func pruneDone(olderThan age: TimeInterval, now: Date = Date()) {
        locked {
            let before = items.count
            items.removeAll { $0.stage == .done && now.timeIntervalSince($0.finishedAt ?? now) >= age }
            if items.count != before { persist() }
        }
    }

    /// Called on launch: work that was mid-lookup when the app died starts over; saving resumes from the downloaded files.
    public func recoverInterrupted() {
        locked {
            for i in items.indices {
                switch items[i].stage {
                case .resolving:
                    items[i].stage = .queued
                    items[i].nextAttempt = nil
                case .saving:
                    items[i].stage = .downloading
                default: break
                }
            }
            persist()
        }
    }

    // MARK: -

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    private func persist() {
        guard let fileURL, let data = try? JobQueue.encoder.encode(items) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - helpers shared by the app engine (kept here so they can be unit-tested)

public enum RangedDownload {
    public static let chunkSize: Int64 = 10 * 1024 * 1024

    /// googlevideo.com refuses un-ranged requests and throttles big ones.
    public static func needsRanges(_ url: URL) -> Bool {
        url.host?.lowercased().hasSuffix("googlevideo.com") == true
    }

    public static func header(offset: Int64, chunk: Int64 = chunkSize) -> String {
        "bytes=\(offset)-\(offset + chunk - 1)"
    }

    /// "bytes 0-10485759/52428800" -> total 52428800
    public static func total(fromContentRange value: String?) -> Int64? {
        guard let value, let t = value.split(separator: "/").last, let n = Int64(t.trimmingCharacters(in: .whitespaces)) else { return nil }
        return n
    }

    /// Decides what to do after a chunk arrived.
    public enum Next: Equatable { case finished(total: Int64), more(offset: Int64, total: Int64?) , failed }
    public static func next(status: Int, bytesReceived: Int64, previousOffset: Int64, contentRange: String?) -> Next {
        guard status == 200 || status == 206, bytesReceived > 0 else { return .failed }
        if status == 200 { return .finished(total: bytesReceived) }   // server ignored the range: it sent everything
        let newOffset = previousOffset + bytesReceived
        if let total = total(fromContentRange: contentRange) {
            return newOffset >= total ? .finished(total: total) : .more(offset: newOffset, total: total)
        }
        return .more(offset: newOffset, total: nil)
    }
}

extension QueueJob {
    /// One line for the queue row.
    public func statusText(now: Date = Date()) -> String {
        switch stage {
        case .queued:
            if let n = nextAttempt, n > now {
                let secs = Int(n.timeIntervalSince(now).rounded(.up))
                return "Retrying in \(secs)s (attempt \(attempts + 1) of \(JobQueue.maxAttempts))"
            }
            return attempts > 0 ? "Retrying…" : "Waiting in the queue…"
        case .resolving: return "Finding the \(platform == .other ? "media" : platform.displayName + " media")…"
        case .downloading:
            let total = files.count
            if total > 1 { return "Downloading \(files.filter(\.isSettled).count) of \(total)…" }
            return isReadyToFinalize ? "Saving…" : "Downloading…"
        case .saving: return "Saving to Photos…"
        case .done: return savedCount == 1 ? "Saved to Photos" : "\(savedCount) items saved to Photos"
        case .failed: return lastError ?? "Couldn't download this."
        }
    }
}

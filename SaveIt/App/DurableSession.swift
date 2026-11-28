import Foundation

/// Identifies one stream of one job inside the background session (stored in `taskDescription`,
/// so it survives the app being killed and relaunched by iOS).
struct PartKey: Hashable {
    let job: UUID
    let file: Int
    let audio: Bool
    /// Byte offset of a ranged chunk (0 for plain downloads).
    let offset: Int64

    var encoded: String { "\(job.uuidString)|\(file)|\(audio ? "a" : "v")|\(offset)" }

    init(job: UUID, file: Int, audio: Bool, offset: Int64) {
        self.job = job; self.file = file; self.audio = audio; self.offset = offset
    }

    init?(_ s: String?) {
        guard let s else { return nil }
        let p = s.split(separator: "|").map(String.init)
        guard p.count == 4, let job = UUID(uuidString: p[0]), let file = Int(p[1]), let offset = Int64(p[3]) else { return nil }
        self.init(job: job, file: file, audio: p[2] == "a", offset: offset)
    }
}

/// The app's single background URLSession. It keeps downloading while SaveIt is suspended, and iOS relaunches the
/// app (handleEventsForBackgroundURLSession) to deliver the results. Downloaded files are moved into a durable
/// folder immediately, because the system deletes them when the delegate callback returns.
final class DurableSession: NSObject, URLSessionDownloadDelegate {
    struct Finished {
        let key: PartKey
        let file: URL?
        let response: HTTPURLResponse?
        let error: Error?
    }

    var onFinished: (Finished) -> Void = { _ in }
    var onProgress: (PartKey, Int64, Int64) -> Void = { _, _, _ in }
    var onEventsFinished: () -> Void = {}

    private let identifier: String
    private var session: URLSession!
    private let lock = NSLock()
    private var moved: [Int: URL] = [:]

    init(identifier: String) {
        self.identifier = identifier
        super.init()
    }

    /// Creating the session is what makes iOS deliver events that finished while we were gone,
    /// so it is done only after the callbacks above are wired.
    func activate() {
        guard session == nil else { return }
        let cfg = URLSessionConfiguration.background(withIdentifier: identifier)
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        cfg.waitsForConnectivity = true
        cfg.allowsCellularAccess = true
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 60 * 60 * 24
        cfg.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func start(_ key: PartKey, request: URLRequest) {
        activate()
        let task = session.downloadTask(with: request)
        task.taskDescription = key.encoded
        task.resume()
    }

    func liveKeys() async -> Set<PartKey> {
        activate()
        let tasks = await session.allTasks
        return Set(tasks.compactMap { $0.state == .completed ? nil : PartKey($0.taskDescription) })
    }

    func cancel(job: UUID) async {
        activate()
        for t in await session.allTasks where PartKey(t.taskDescription)?.job == job { t.cancel() }
    }

    // MARK: delegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = PartKey(downloadTask.taskDescription) else { return }
        onProgress(key, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let dest = Downloader.durableDir().appendingPathComponent(UUID().uuidString + ".download")
        if (try? FileManager.default.moveItem(at: location, to: dest)) != nil {
            lock.lock(); moved[downloadTask.taskIdentifier] = dest; lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let file = moved.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let key = PartKey(task.taskDescription) else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        onFinished(Finished(key: key, file: error == nil ? file : nil, response: task.response as? HTTPURLResponse, error: error))
        if error != nil, let file { try? FileManager.default.removeItem(at: file) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onEventsFinished()
    }
}

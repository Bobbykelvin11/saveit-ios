import Foundation

enum DownloadError: Error, LocalizedError {
    case http(Int)
    case notMedia
    case empty

    var errorDescription: String? {
        switch self {
        case .http(let c): return c == 403 ? "The site refused the download (HTTP 403)." : "Download failed (HTTP \(c))."
        case .notMedia: return "The link returned a web page instead of a video or photo."
        case .empty: return "The download was empty."
        }
    }
}

/// In-process URLSession download wrapper with progress. The share extension uses it (under an expiring
/// activity so it keeps running after the sheet closes). The main app's durable queue uses DurableSession instead.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    /// Identifier of the main app's durable background session (see JobEngine / DurableSession).
    static let backgroundID = "com.bobbymedia.saveit.bg"

    private var session: URLSession!
    private let lock = NSLock()
    private var waiters: [Int: Waiter] = [:]

    private final class Waiter {
        let progress: (Int64, Int64) -> Void
        let continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>
        var file: URL?
        var response: HTTPURLResponse?
        init(progress: @escaping (Int64, Int64) -> Void, continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>) {
            self.progress = progress
            self.continuation = continuation
        }
    }

    init(background: Bool) {
        super.init()
        let cfg: URLSessionConfiguration
        if background {
            cfg = .background(withIdentifier: Downloader.backgroundID)
            cfg.isDiscretionary = false
            cfg.sessionSendsLaunchEvents = true
        } else {
            cfg = .default
        }
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 60 * 60 * 3
        cfg.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    static func workDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SaveIt", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Downloads to a temp file with the right extension (sniffed from MIME + magic bytes).
    func download(_ url: URL, headers: [String: String], kind: MediaKind,
                  progress: @escaping (_ done: Int64, _ total: Int64) -> Void) async throws -> URL {
        let result: (URL, HTTPURLResponse)
        if url.host?.contains("googlevideo.com") == true {
            result = try await chunked(url, headers: headers, progress: progress)
        } else {
            result = try await fetch(Downloader.makeRequest(url, headers: headers), progress: progress)
        }
        let (raw, resp) = result
        guard (200..<300).contains(resp.statusCode) else {
            try? FileManager.default.removeItem(at: raw)
            throw DownloadError.http(resp.statusCode)
        }
        return try Downloader.finalizeFile(raw: raw, contentType: resp.value(forHTTPHeaderField: "Content-Type"),
                                           url: url, kind: kind, into: Downloader.workDir())
    }

    /// Checks a downloaded file (not empty, not a web page), gives it the right extension and moves it into `dir`.
    static func finalizeFile(raw: URL, contentType: String?, url: URL, kind: MediaKind, into dir: URL) throws -> URL {
        let head = (try? FileHandle(forReadingFrom: raw)).map { h -> Data in
            defer { try? h.close() }
            return h.readData(ofLength: 32)
        } ?? Data()
        let size = (try? FileManager.default.attributesOfItem(atPath: raw.path)[.size] as? Int) ?? 0
        if size == 0 {
            try? FileManager.default.removeItem(at: raw)
            throw DownloadError.empty
        }
        if Parsers.looksLikeHTML(head) {
            try? FileManager.default.removeItem(at: raw)
            throw DownloadError.notMedia
        }
        let ext = Parsers.fileExtension(mime: contentType, head: head, url: url, kind: kind)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let final = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try FileManager.default.moveItem(at: raw, to: final)
        return final
    }

    /// Where the durable queue keeps half-finished work. Not tmp: iOS may clear tmp while the app isn't running.
    static func durableDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SaveItWork", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeRequest(_ url: URL, headers: [String: String], range: String? = nil) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(Resolver.safariUA, forHTTPHeaderField: "User-Agent")
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        if let range { r.setValue(range, forHTTPHeaderField: "Range") }
        return r
    }

    /// googlevideo.com refuses un-ranged requests and throttles big ones: fetch 10 MB ranges.
    private func chunked(_ url: URL, headers: [String: String], progress: @escaping (Int64, Int64) -> Void) async throws -> (URL, HTTPURLResponse) {
        let chunk: Int64 = 10 * 1024 * 1024
        let out = Downloader.workDir().appendingPathComponent(UUID().uuidString + ".part")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }
        var start: Int64 = 0
        var total: Int64 = -1
        var lastResp: HTTPURLResponse?
        repeat {
            let end = start + chunk - 1
            let base = start
            let (part, resp) = try await fetch(Downloader.makeRequest(url, headers: headers, range: "bytes=\(start)-\(end)")) { done, _ in
                progress(base + done, total)
            }
            defer { try? FileManager.default.removeItem(at: part) }
            guard resp.statusCode == 206 || resp.statusCode == 200 else { throw DownloadError.http(resp.statusCode) }
            lastResp = resp
            if let cr = resp.value(forHTTPHeaderField: "Content-Range"), let t = cr.split(separator: "/").last, let n = Int64(t) {
                total = n
            } else if resp.statusCode == 200 {
                total = start + Int64((try? Data(contentsOf: part, options: .mappedIfSafe).count) ?? 0)
            }
            let data = try Data(contentsOf: part, options: .mappedIfSafe)
            if data.isEmpty { break }
            try handle.write(contentsOf: data)
            start += Int64(data.count)
            progress(start, total)
            if resp.statusCode == 200 { break }
        } while total < 0 || start < total
        guard let r = lastResp else { throw DownloadError.empty }
        // report as a plain 200 with the real content type
        let fixed = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": r.value(forHTTPHeaderField: "Content-Type") ?? "video/mp4"]) ?? r
        return (out, fixed)
    }

    func fetch(_ request: URLRequest, progress: @escaping (Int64, Int64) -> Void) async throws -> (URL, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { c in
            let task = session.downloadTask(with: request)
            lock.lock()
            waiters[task.taskIdentifier] = Waiter(progress: progress, continuation: c)
            lock.unlock()
            task.resume()
        }
    }

    private func waiter(_ task: URLSessionTask) -> Waiter? {
        lock.lock(); defer { lock.unlock() }
        return waiters[task.taskIdentifier]
    }

    // MARK: delegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        waiter(downloadTask)?.progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temp file is deleted when this returns, so move it now.
        let dest = Downloader.workDir().appendingPathComponent(UUID().uuidString + ".download")
        try? FileManager.default.moveItem(at: location, to: dest)
        if let w = waiter(downloadTask) {
            w.file = dest
            w.response = downloadTask.response as? HTTPURLResponse
        } else {
            try? FileManager.default.removeItem(at: dest) // orphan from a previous launch
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let w = waiters.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let w else { return }
        if let error {
            w.continuation.resume(throwing: error)
        } else if let f = w.file, let r = w.response ?? (task.response as? HTTPURLResponse) {
            w.continuation.resume(returning: (f, r))
        } else {
            w.continuation.resume(throwing: DownloadError.empty)
        }
    }

}

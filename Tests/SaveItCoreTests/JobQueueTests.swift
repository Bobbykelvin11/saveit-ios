import XCTest
@testable import SaveItCore

final class JobQueueTests: XCTestCase {
    private let a = URL(string: "https://www.tiktok.com/@u/video/1")!
    private let b = URL(string: "https://x.com/u/status/2")!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func tmpFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString).json")
    }

    private func item(_ s: String, audio: String? = nil) -> MediaItem {
        MediaItem(kind: .video, url: URL(string: s)!, audioURL: audio.flatMap(URL.init(string:)))
    }

    func testEnqueueDedupesActiveLinks() {
        let q = JobQueue(fileURL: nil)
        let first = q.enqueue(url: a, origin: .share, now: t0)
        let again = q.enqueue(url: a, origin: .app, now: t0)
        XCTAssertTrue(first.isNew)
        XCTAssertFalse(again.isNew)
        XCTAssertEqual(first.job.id, again.job.id)
        XCTAssertEqual(q.jobs.count, 1)
        XCTAssertEqual(first.job.platform, .tiktok)
    }

    func testStoryJobsAreNotDeduped() {
        let q = JobQueue(fileURL: nil)
        let files = [JobFile(item: item("https://cdn.example/1.mp4"))]
        q.enqueue(url: a, origin: .story, files: files, now: t0)
        let second = q.enqueue(url: a, origin: .story, files: files, now: t0)
        XCTAssertTrue(second.isNew)
        XCTAssertEqual(q.jobs.count, 2)
        XCTAssertTrue(q.jobs.allSatisfy(\.preResolved))
    }

    func testPersistsAcrossRelaunch() {
        let f = tmpFile()
        defer { try? FileManager.default.removeItem(at: f) }
        let q = JobQueue(fileURL: f)
        let j = q.enqueue(url: a, origin: .share, quality: .p720, now: t0).job
        q.update(j.id) {
            $0.stage = .downloading
            $0.files = [JobFile(item: self.item("https://cdn.example/v.mp4", audio: "https://cdn.example/a.m4a"))]
            $0.files[0].video.rangeOffset = 1234
        }
        let reloaded = JobQueue(fileURL: f)
        XCTAssertEqual(reloaded.jobs.count, 1)
        let r = reloaded.jobs[0]
        XCTAssertEqual(r.id, j.id)
        XCTAssertEqual(r.quality, .p720)
        XCTAssertEqual(r.stage, .downloading)
        XCTAssertEqual(r.files[0].video.rangeOffset, 1234)
        XCTAssertNotNil(r.files[0].audio)
        XCTAssertEqual(r.createdAt, t0)
    }

    func testCorruptFileStartsEmpty() throws {
        let f = tmpFile()
        defer { try? FileManager.default.removeItem(at: f) }
        try Data("not json".utf8).write(to: f)
        let q = JobQueue(fileURL: f)
        XCTAssertTrue(q.jobs.isEmpty)
        q.enqueue(url: a, origin: .app, now: t0)
        XCTAssertEqual(JobQueue(fileURL: f).jobs.count, 1)
    }

    func testRetryBackoffThenGiveUp() {
        let q = JobQueue(fileURL: nil)
        let id = q.enqueue(url: a, origin: .app, now: t0).job.id
        XCTAssertEqual(q.runnable(now: t0).count, 1)

        XCTAssertEqual(q.fail(id, message: "boom", retryable: true, now: t0), .queued)
        XCTAssertEqual(q.job(id)?.nextAttempt, t0.addingTimeInterval(10))
        XCTAssertTrue(q.runnable(now: t0.addingTimeInterval(5)).isEmpty)
        XCTAssertEqual(q.runnable(now: t0.addingTimeInterval(10)).count, 1)
        XCTAssertEqual(q.nextWake(now: t0), t0.addingTimeInterval(10))

        XCTAssertEqual(q.fail(id, message: "boom", retryable: true, now: t0), .queued)
        XCTAssertEqual(q.job(id)?.nextAttempt, t0.addingTimeInterval(45))
        XCTAssertEqual(q.fail(id, message: "boom", retryable: true, now: t0), .queued)
        XCTAssertEqual(q.job(id)?.nextAttempt, t0.addingTimeInterval(180))
        // 4th failure = out of attempts
        XCTAssertEqual(q.fail(id, message: "last", retryable: true, now: t0), .failed)
        XCTAssertEqual(q.job(id)?.stage, .failed)
        XCTAssertEqual(q.job(id)?.lastError, "last")
        XCTAssertNil(q.job(id)?.nextAttempt)
        XCTAssertTrue(q.runnable(now: t0.addingTimeInterval(9999)).isEmpty)
    }

    func testNonRetryableFailsImmediately() {
        let q = JobQueue(fileURL: nil)
        let id = q.enqueue(url: a, origin: .app, now: t0).job.id
        XCTAssertEqual(q.fail(id, message: "Photos denied", retryable: false, now: t0), .failed)
        XCTAssertEqual(q.job(id)?.attempts, 1)
    }

    func testManualRetryResetsFailedJob() {
        let q = JobQueue(fileURL: nil)
        let id = q.enqueue(url: a, origin: .app, now: t0).job.id
        q.fail(id, message: "no", retryable: false, skipStep: "tikwm", now: t0)
        XCTAssertEqual(q.job(id)?.skippedSteps, ["tikwm"])
        q.retry(id, now: t0)
        let j = q.job(id)!
        XCTAssertEqual(j.stage, .queued)
        XCTAssertEqual(j.attempts, 0)
        XCTAssertNil(j.lastError)
        XCTAssertTrue(j.skippedSteps.isEmpty)
        XCTAssertEqual(q.runnable(now: t0).count, 1)
    }

    func testFailedLinkIsReplacedByFreshRequest() {
        let q = JobQueue(fileURL: nil)
        let id = q.enqueue(url: a, origin: .app, now: t0).job.id
        q.fail(id, message: "no", retryable: false, now: t0)
        let again = q.enqueue(url: a, origin: .share, now: t0)
        XCTAssertTrue(again.isNew)
        XCTAssertEqual(q.jobs.count, 1)
        XCTAssertNotEqual(again.job.id, id)
    }

    func testSkipStepAndResetFilesForResolvedJob() {
        let q = JobQueue(fileURL: nil)
        let id = q.enqueue(url: a, origin: .share, now: t0).job.id
        q.update(id) {
            $0.stage = .downloading
            $0.stepName = "tikwm"
            $0.files = [JobFile(item: self.item("https://cdn.example/v.mp4"))]
        }
        q.fail(id, message: "HTTP 403", retryable: true, resetFiles: true, skipStep: "tikwm", now: t0)
        let j = q.job(id)!
        XCTAssertTrue(j.files.isEmpty)
        XCTAssertEqual(j.skippedSteps, ["tikwm"])
        XCTAssertEqual(j.stage, .queued)
        // skipping the same step twice doesn't duplicate it
        q.fail(id, message: "again", retryable: true, skipStep: "tikwm", now: t0)
        XCTAssertEqual(q.job(id)?.skippedSteps, ["tikwm"])
    }

    func testResetFilesKeepsStoryURLsAndSavedItems() {
        let q = JobQueue(fileURL: nil)
        var f0 = JobFile(item: item("https://cdn.example/1.mp4"))
        f0.saved = true
        var f1 = JobFile(item: item("https://cdn.example/2.mp4"))
        f1.video.status = .failed
        let id = q.enqueue(url: a, origin: .story, files: [f0, f1], now: t0).job.id
        q.fail(id, message: "x", retryable: true, resetFiles: true, now: t0)
        let j = q.job(id)!
        XCTAssertEqual(j.files.count, 2)
        XCTAssertTrue(j.files[0].saved)
        XCTAssertEqual(j.files[1].video.status, .pending)
    }

    func testReadyToFinalize() {
        var j = QueueJob(id: UUID(), url: a, platform: .tiktok, origin: .app, quality: nil, createdAt: t0)
        XCTAssertFalse(j.isReadyToFinalize) // no files yet
        j.files = [JobFile(item: item("https://cdn.example/v.mp4", audio: "https://cdn.example/a.m4a"))]
        XCTAssertFalse(j.isReadyToFinalize)
        j.files[0].video.status = .done
        XCTAssertFalse(j.isReadyToFinalize) // audio still pending
        j.files[0].audio?.status = .failed
        XCTAssertTrue(j.isReadyToFinalize)  // audio gave up: save video without it
        j.files.append(JobFile(item: item("https://cdn.example/w.mp4")))
        XCTAssertFalse(j.isReadyToFinalize)
        j.files[1].video.status = .failed
        XCTAssertTrue(j.isReadyToFinalize)
    }

    func testRecoverInterrupted() {
        let q = JobQueue(fileURL: nil)
        let r = q.enqueue(url: a, origin: .app, now: t0).job.id
        let s = q.enqueue(url: b, origin: .app, now: t0).job.id
        q.update(r) { $0.stage = .resolving }
        q.update(s) { $0.stage = .saving }
        q.recoverInterrupted()
        XCTAssertEqual(q.job(r)?.stage, .queued)
        XCTAssertEqual(q.job(s)?.stage, .downloading)
    }

    func testRunnableIsOldestFirstAndSkipsBusyJobs() {
        let q = JobQueue(fileURL: nil)
        let second = q.enqueue(url: b, origin: .app, now: t0.addingTimeInterval(5)).job.id
        let first = q.enqueue(url: a, origin: .app, now: t0).job.id
        let busy = q.enqueue(url: URL(string: "https://youtu.be/dQw4w9WgXcQ")!, origin: .app, now: t0).job.id
        q.update(busy) { $0.stage = .downloading }
        XCTAssertEqual(q.runnable(now: t0.addingTimeInterval(10)).map(\.id), [first, second])
    }

    func testCompleteAndPrune() {
        let q = JobQueue(fileURL: nil)
        let id = q.enqueue(url: a, origin: .app, now: t0).job.id
        q.complete(id, saved: 2, failed: 1, now: t0)
        XCTAssertEqual(q.job(id)?.stage, .done)
        XCTAssertEqual(q.job(id)?.savedCount, 2)
        q.pruneDone(olderThan: 60, now: t0.addingTimeInterval(30))
        XCTAssertEqual(q.jobs.count, 1)
        q.pruneDone(olderThan: 60, now: t0.addingTimeInterval(61))
        XCTAssertTrue(q.jobs.isEmpty)
    }

    func testDoneJobIsNotDedupedAgainstNewRequest() {
        let q = JobQueue(fileURL: nil)
        let id = q.enqueue(url: a, origin: .app, now: t0).job.id
        q.complete(id, saved: 1, failed: 0, now: t0)
        XCTAssertTrue(q.enqueue(url: a, origin: .app, now: t0).isNew)
    }

    func testMultipleLinksQueueIndependently() {
        let q = JobQueue(fileURL: nil)
        let ids = (1...5).map { q.enqueue(url: URL(string: "https://x.com/u/status/\($0)")!, origin: .share, now: t0.addingTimeInterval(Double($0))).job.id }
        XCTAssertEqual(q.runnable(now: t0.addingTimeInterval(10)).map(\.id), ids)
        q.fail(ids[2], message: "x", retryable: true, now: t0.addingTimeInterval(10))
        XCTAssertEqual(q.runnable(now: t0.addingTimeInterval(11)).count, 4)
        XCTAssertEqual(q.runnable(now: t0.addingTimeInterval(21)).count, 5)
    }
}

final class RangedDownloadTests: XCTestCase {
    func testHostDetection() {
        XCTAssertTrue(RangedDownload.needsRanges(URL(string: "https://rr3---sn-abc.googlevideo.com/videoplayback?x=1")!))
        XCTAssertFalse(RangedDownload.needsRanges(URL(string: "https://v16.tiktokcdn.com/a.mp4")!))
        XCTAssertFalse(RangedDownload.needsRanges(URL(string: "https://notgooglevideo.com.evil.example/a.mp4")!))
    }

    func testHeaderAndTotal() {
        XCTAssertEqual(RangedDownload.header(offset: 0), "bytes=0-10485759")
        XCTAssertEqual(RangedDownload.header(offset: 10_485_760), "bytes=10485760-20971519")
        XCTAssertEqual(RangedDownload.total(fromContentRange: "bytes 0-10485759/52428800"), 52_428_800)
        XCTAssertNil(RangedDownload.total(fromContentRange: "bytes 0-9/*"))
        XCTAssertNil(RangedDownload.total(fromContentRange: nil))
    }

    func testChunkChain() {
        let total: Int64 = 25 * 1024 * 1024
        let c = RangedDownload.chunkSize
        XCTAssertEqual(RangedDownload.next(status: 206, bytesReceived: c, previousOffset: 0, contentRange: "bytes 0-\(c - 1)/\(total)"),
                       .more(offset: c, total: total))
        XCTAssertEqual(RangedDownload.next(status: 206, bytesReceived: c, previousOffset: c, contentRange: "bytes \(c)-\(2 * c - 1)/\(total)"),
                       .more(offset: 2 * c, total: total))
        XCTAssertEqual(RangedDownload.next(status: 206, bytesReceived: total - 2 * c, previousOffset: 2 * c, contentRange: "bytes \(2 * c)-\(total - 1)/\(total)"),
                       .finished(total: total))
    }

    func testServerIgnoringRangeAndErrors() {
        XCTAssertEqual(RangedDownload.next(status: 200, bytesReceived: 5000, previousOffset: 0, contentRange: nil), .finished(total: 5000))
        XCTAssertEqual(RangedDownload.next(status: 403, bytesReceived: 100, previousOffset: 0, contentRange: nil), .failed)
        XCTAssertEqual(RangedDownload.next(status: 206, bytesReceived: 0, previousOffset: 0, contentRange: nil), .failed)
        XCTAssertEqual(RangedDownload.next(status: 206, bytesReceived: 10, previousOffset: 0, contentRange: nil), .more(offset: 10, total: nil))
    }

    func testStatusText() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var j = QueueJob(id: UUID(), url: URL(string: "https://www.tiktok.com/@u/video/1")!, platform: .tiktok, origin: .share, quality: nil, createdAt: t0)
        XCTAssertEqual(j.statusText(now: t0), "Waiting in the queue…")
        j.attempts = 1
        j.nextAttempt = t0.addingTimeInterval(10)
        XCTAssertEqual(j.statusText(now: t0), "Retrying in 10s (attempt 2 of 4)")
        j.stage = .resolving
        XCTAssertEqual(j.statusText(now: t0), "Finding the TikTok media…")
        j.stage = .done
        j.savedCount = 3
        XCTAssertEqual(j.statusText(now: t0), "3 items saved to Photos")
        j.stage = .failed
        j.lastError = "HTTP 403"
        XCTAssertEqual(j.statusText(now: t0), "HTTP 403")
    }
}

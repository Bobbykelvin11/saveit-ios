import AVFoundation

/// Joins a video-only and an audio-only file (YouTube HD, Reddit) into one MP4 on the device,
/// without re-encoding (passthrough keeps full HD quality).
enum Merger {
    enum MergeError: Error, LocalizedError {
        case noVideo, exportFailed(String)
        var errorDescription: String? {
            switch self {
            case .noVideo: return "The video stream had no picture."
            case .exportFailed(let s): return "Couldn't join video and audio: \(s)"
            }
        }
    }

    static func merge(video: URL, audio: URL) async throws -> URL {
        let va = AVURLAsset(url: video)
        let aa = AVURLAsset(url: audio)
        guard let vTrack = try await va.loadTracks(withMediaType: .video).first else { throw MergeError.noVideo }
        let vDuration = try await va.load(.duration)
        let comp = AVMutableComposition()
        guard let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw MergeError.noVideo }
        try cv.insertTimeRange(CMTimeRange(start: .zero, duration: vDuration), of: vTrack, at: .zero)
        cv.preferredTransform = try await vTrack.load(.preferredTransform)

        if let aTrack = try await aa.loadTracks(withMediaType: .audio).first {
            let aDuration = try await aa.load(.duration)
            if let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try ca.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(vDuration, aDuration)), of: aTrack, at: .zero)
            }
        }

        var lastError = "unknown"
        for (preset, type, ext) in [(AVAssetExportPresetPassthrough, AVFileType.mp4, "mp4"),
                                    (AVAssetExportPresetPassthrough, AVFileType.mov, "mov"),
                                    (AVAssetExportPresetHighestQuality, AVFileType.mp4, "mp4")] {
            let out = Downloader.workDir().appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            guard let s = AVAssetExportSession(asset: comp, presetName: preset), s.supportedFileTypes.contains(type) else { continue }
            s.outputURL = out
            s.outputFileType = type
            s.shouldOptimizeForNetworkUse = true
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                s.exportAsynchronously { c.resume() }
            }
            if s.status == .completed { return out }
            lastError = s.error?.localizedDescription ?? "status \(s.status.rawValue)"
            try? FileManager.default.removeItem(at: out)
        }
        throw MergeError.exportFailed(lastError)
    }
}

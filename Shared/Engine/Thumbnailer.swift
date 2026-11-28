import AVFoundation
import ImageIO
import UIKit

/// Small JPEG preview of a downloaded video or image (history grid, notification attachment).
enum Thumbnailer {
    static func make(from media: URL, kind: MediaKind) async -> Data? {
        if kind == .video || PhotoSaver.isVideoFile(media) {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: media))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            let t = CMTime(seconds: 0.4, preferredTimescale: 600)
            guard let cg = (try? gen.copyCGImage(at: t, actualTime: nil)) ?? (try? gen.copyCGImage(at: .zero, actualTime: nil)) else { return nil }
            return UIImage(cgImage: cg).jpegData(compressionQuality: 0.75)
        }
        guard let src = CGImageSourceCreateWithURL(media as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.75)
    }
}

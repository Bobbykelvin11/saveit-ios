import Photos
import UIKit

/// Saves files into the Photos gallery with add-only access (NSPhotoLibraryAddUsageDescription).
enum PhotoSaver {
    enum SaveError: Error, LocalizedError {
        case denied, unsupported(String), failed(String)
        var errorDescription: String? {
            switch self {
            case .denied: return "SaveIt can't add to Photos. Turn it on in Settings › SaveIt › Photos › Add Photos Only."
            case .unsupported(let e): return "Photos can't store .\(e) files."
            case .failed(let s): return "Couldn't save to Photos: \(s)"
            }
        }
    }

    static func ensureAccess() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }
    }

    static func isVideoFile(_ url: URL) -> Bool {
        ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
    }

    /// Returns the file that was actually saved (WebP/AVIF get converted to JPEG first).
    @discardableResult
    static func save(_ file: URL) async throws -> URL {
        let ext = file.pathExtension.lowercased()
        var toSave = file
        let isVideo = isVideoFile(file)
        if ext == "webm" || ext == "mkv" { throw SaveError.unsupported(ext) }
        if ["m4a", "mp3", "ogg", "opus", "wav"].contains(ext) { throw SaveError.unsupported(ext) }
        if !isVideo && !["jpg", "jpeg", "png", "gif", "heic", "heif"].contains(ext) {
            // webp / avif / unknown image -> JPEG
            guard let img = UIImage(contentsOfFile: file.path), let jpg = img.jpegData(compressionQuality: 0.95) else {
                throw SaveError.unsupported(ext)
            }
            toSave = file.deletingPathExtension().appendingPathExtension("jpg")
            try jpg.write(to: toSave)
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                let opts = PHAssetResourceCreationOptions()
                opts.shouldMoveFile = false
                req.addResource(with: isVideo ? .video : .photo, fileURL: toSave, options: opts)
            }
        } catch {
            throw SaveError.failed(error.localizedDescription)
        }
        return toSave
    }
}

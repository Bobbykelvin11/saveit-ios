import Foundation

/// What kind of file a resolved media item is.
public enum MediaKind: String, Codable, Sendable {
    case video, photo, gif, audio
}

/// One downloadable file (a carousel post produces several).
public struct MediaItem: Codable, Equatable, Hashable, Sendable {
    public var kind: MediaKind
    public var url: URL
    /// Separate audio stream that has to be merged into `url` (YouTube adaptive, Reddit DASH).
    public var audioURL: URL?
    /// Extra audio URLs to try if `audioURL` 404s (Reddit uses several naming schemes).
    public var audioFallbacks: [URL]
    public var thumbnail: URL?
    public var width: Int?
    public var height: Int?
    public var headers: [String: String]

    public init(kind: MediaKind, url: URL, audioURL: URL? = nil, audioFallbacks: [URL] = [],
                thumbnail: URL? = nil, width: Int? = nil, height: Int? = nil, headers: [String: String] = [:]) {
        self.kind = kind
        self.url = url
        self.audioURL = audioURL
        self.audioFallbacks = audioFallbacks
        self.thumbnail = thumbnail
        self.width = width
        self.height = height
        self.headers = headers
    }

    public var needsMerge: Bool { audioURL != nil }
}

public struct ResolveResult: Equatable, Sendable {
    public var items: [MediaItem]
    public var title: String?
    /// Which resolver produced it ("tikwm", "cobalt rue-cobalt.xenon.zone", ...).
    public var source: String
    /// Internal resolver step name (used to skip it on retry).
    public var stepName: String = ""

    public init(items: [MediaItem], title: String? = nil, source: String) {
        self.items = items
        self.title = title
        self.source = source
    }
}

/// Quality choice. `best` = highest available.
public enum Quality: String, CaseIterable, Codable, Sendable, Identifiable {
    case best, p1080, p720, p480

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .best: return "Best"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p480: return "480p"
        }
    }

    public var maxHeight: Int? {
        switch self {
        case .best: return nil
        case .p1080: return 1080
        case .p720: return 720
        case .p480: return 480
        }
    }

    /// Value for cobalt's `videoQuality` field.
    public var cobaltValue: String {
        switch self {
        case .best: return "max"
        case .p1080: return "1080"
        case .p720: return "720"
        case .p480: return "480"
        }
    }
}

public enum ResolveError: Error, LocalizedError, Equatable {
    case noLink
    case nothingFound(String)
    case server(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .noLink: return "No link found. Copy or share a link to a post."
        case .nothingFound(let s): return "No downloadable video or photo found (\(s))."
        case .server(let s): return s
        case .unsupported(let s): return s
        }
    }
}

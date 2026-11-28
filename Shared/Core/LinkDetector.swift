import Foundation

public enum Platform: String, Codable, Sendable, CaseIterable {
    case tiktok, instagram, twitter, youtube, facebook, reddit, pinterest, snapchat, vimeo
    case threads, bluesky, tumblr, twitch, soundcloud, dailymotion, streamable, direct, other

    public var displayName: String {
        switch self {
        case .tiktok: return "TikTok"
        case .instagram: return "Instagram"
        case .twitter: return "X / Twitter"
        case .youtube: return "YouTube"
        case .facebook: return "Facebook"
        case .reddit: return "Reddit"
        case .pinterest: return "Pinterest"
        case .snapchat: return "Snapchat"
        case .vimeo: return "Vimeo"
        case .threads: return "Threads"
        case .bluesky: return "Bluesky"
        case .tumblr: return "Tumblr"
        case .twitch: return "Twitch"
        case .soundcloud: return "SoundCloud"
        case .dailymotion: return "Dailymotion"
        case .streamable: return "Streamable"
        case .direct: return "Direct file"
        case .other: return "Web"
        }
    }

    /// SF Symbol used in the history grid.
    public var symbol: String {
        switch self {
        case .tiktok: return "music.note"
        case .instagram: return "camera"
        case .twitter: return "bubble.left"
        case .youtube: return "play.rectangle"
        case .facebook: return "person.2"
        case .reddit: return "text.bubble"
        case .pinterest: return "pin"
        case .snapchat: return "bolt"
        case .vimeo: return "film"
        case .soundcloud: return "waveform"
        case .direct: return "doc"
        default: return "globe"
        }
    }
}

public enum LinkDetector {
    static let mediaExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm"]

    private static let urlRegex = try! NSRegularExpression(
        pattern: #"(?i)\b((?:https?://|www\.)[^\s<>"'`]+|(?:vm|vt|m)\.tiktok\.com/[^\s<>"'`]+|youtu\.be/[^\s<>"'`]+|pin\.it/[^\s<>"'`]+|fb\.watch/[^\s<>"'`]+|(?:x|twitter|instagram|tiktok|reddit|youtube|facebook)\.com/[^\s<>"'`]+)"#)

    /// All links in a piece of shared text, in order, de-duplicated.
    public static func urls(in text: String) -> [URL] {
        let ns = text as NSString
        var out: [URL] = []
        var seen = Set<String>()
        for m in urlRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var s = ns.substring(with: m.range(at: 1))
            s = trimTrailing(s)
            if !s.lowercased().hasPrefix("http") { s = "https://" + s }
            guard let u = URL(string: s), let host = u.host, host.contains(".") else { continue }
            if seen.insert(u.absoluteString).inserted { out.append(u) }
        }
        return out
    }

    public static func firstURL(in text: String) -> URL? {
        urls(in: text).first
    }

    static func trimTrailing(_ s: String) -> String {
        var s = s
        let junk: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "'", "\"", "»", "”", "’"]
        while let last = s.last, junk.contains(last) {
            // keep a ")" that closes a "(" inside the URL (wikipedia style)
            if last == ")" && s.filter({ $0 == "(" }).count >= s.filter({ $0 == ")" }).count { break }
            s.removeLast()
        }
        return s
    }

    static func hostMatches(_ host: String, _ domains: [String]) -> Bool {
        let h = host.lowercased()
        return domains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    public static func platform(of url: URL) -> Platform {
        guard let host = url.host?.lowercased() else { return .other }
        if hostMatches(host, ["tiktok.com", "tiktokv.com"]) { return .tiktok }
        if hostMatches(host, ["instagram.com", "instagr.am", "ddinstagram.com"]) { return .instagram }
        if hostMatches(host, ["twitter.com", "x.com", "fxtwitter.com", "vxtwitter.com", "fixupx.com", "fixvx.com", "t.co"]) { return .twitter }
        if hostMatches(host, ["youtube.com", "youtu.be", "youtube-nocookie.com"]) { return .youtube }
        if hostMatches(host, ["facebook.com", "fb.watch", "fb.com"]) { return .facebook }
        if hostMatches(host, ["reddit.com", "redd.it"]) { return .reddit }
        if hostMatches(host, ["pinterest.com", "pin.it"]) || host.contains("pinterest.") { return .pinterest }
        if hostMatches(host, ["snapchat.com"]) { return .snapchat }
        if hostMatches(host, ["vimeo.com"]) { return .vimeo }
        if hostMatches(host, ["threads.net", "threads.com"]) { return .threads }
        if hostMatches(host, ["bsky.app"]) { return .bluesky }
        if hostMatches(host, ["tumblr.com"]) { return .tumblr }
        if hostMatches(host, ["twitch.tv"]) { return .twitch }
        if hostMatches(host, ["soundcloud.com"]) { return .soundcloud }
        if hostMatches(host, ["dailymotion.com", "dai.ly"]) { return .dailymotion }
        if hostMatches(host, ["streamable.com"]) { return .streamable }
        if isDirectMedia(url) { return .direct }
        return .other
    }

    public static func isDirectMedia(_ url: URL) -> Bool {
        mediaExtensions.contains(url.pathExtension.lowercased())
    }

    public static func directKind(_ url: URL) -> MediaKind {
        let e = url.pathExtension.lowercased()
        if videoExtensions.contains(e) { return .video }
        if e == "gif" { return .gif }
        return .photo
    }

    public static func youtubeID(_ url: URL) -> String? {
        guard platform(of: url) == .youtube else { return nil }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let v = comps?.queryItems?.first(where: { $0.name == "v" })?.value, isYouTubeID(v) { return v }
        let parts = url.path.split(separator: "/").map(String.init)
        if url.host?.lowercased().hasSuffix("youtu.be") == true, let first = parts.first, isYouTubeID(first) { return first }
        for (i, p) in parts.enumerated() where ["shorts", "embed", "live", "v", "e"].contains(p) && i + 1 < parts.count {
            if isYouTubeID(parts[i + 1]) { return parts[i + 1] }
        }
        return nil
    }

    static func isYouTubeID(_ s: String) -> Bool {
        s.count == 11 && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && s.allSatisfy(\.isASCII)
    }

    public static func isYouTubeShort(_ url: URL) -> Bool {
        url.path.lowercased().contains("/shorts/")
    }

    public static func tweetID(_ url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(where: { $0 == "status" || $0 == "statuses" }), i + 1 < parts.count {
            let id = parts[i + 1]
            if !id.isEmpty, id.allSatisfy(\.isNumber) { return id }
        }
        return nil
    }

    public static func instagramShortcode(_ url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(where: { ["p", "reel", "reels", "tv"].contains($0) }), i + 1 < parts.count {
            let code = parts[i + 1]
            if !code.isEmpty, code.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) { return code }
        }
        return nil
    }

    public static func isInstagramStory(_ url: URL) -> Bool {
        url.path.lowercased().hasPrefix("/stories/")
    }

    /// Reddit "share" links (/r/x/s/abc, redd.it/abc) and pin.it / fb.watch / t.co need their redirect followed first.
    public static func needsExpansion(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if hostMatches(host, ["pin.it", "fb.watch", "t.co", "dai.ly"]) { return true }
        if host == "redd.it" { return true }
        if host == "v.redd.it" && url.pathComponents.count == 2 { return true }
        if hostMatches(host, ["reddit.com"]) {
            let parts = url.path.split(separator: "/")
            if parts.count >= 4 && parts[2] == "s" { return true }
        }
        return false
    }

    /// Canonical Reddit JSON endpoint for a post link.
    public static func redditJSONURL(_ url: URL) -> URL? {
        guard platform(of: url) == .reddit, let host = url.host?.lowercased(), host != "v.redd.it", host != "i.redd.it" else { return nil }
        var path = url.path
        guard path.contains("/comments/") else { return nil }
        while path.hasSuffix("/") { path.removeLast() }
        return URL(string: "https://www.reddit.com\(path).json?raw_json=1")
    }

    /// The deep link the share extension uses to hand a URL to the main app.
    public static func deepLink(for url: URL, quality: Quality? = nil) -> URL {
        var c = URLComponents()
        c.scheme = "saveit"
        c.host = "dl"
        var items = [URLQueryItem(name: "url", value: url.absoluteString)]
        if let q = quality { items.append(URLQueryItem(name: "q", value: q.rawValue)) }
        c.queryItems = items
        return c.url!
    }

    /// Parses saveit://dl?url=... (also savit://).
    public static func parseDeepLink(_ url: URL) -> (url: URL, quality: Quality?)? {
        guard let scheme = url.scheme?.lowercased(), scheme == "saveit" || scheme == "savit" else { return nil }
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let raw = c?.queryItems?.first(where: { $0.name == "url" })?.value, let target = firstURL(in: raw) else { return nil }
        let q = c?.queryItems?.first(where: { $0.name == "q" })?.value.flatMap(Quality.init(rawValue:))
        return (target, q)
    }
}

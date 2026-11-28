import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - models

public enum StoryPlatform: String, CaseIterable, Identifiable, Codable, Sendable {
    case instagram, snapchat, tiktok
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .instagram: return "Instagram"
        case .snapchat: return "Snapchat"
        case .tiktok: return "TikTok"
        }
    }
    public var platform: Platform {
        switch self {
        case .instagram: return .instagram
        case .snapchat: return .snapchat
        case .tiktok: return .tiktok
        }
    }
}

public struct StoryUser: Equatable, Sendable {
    public var username: String
    public var name: String?
    public var avatar: URL?
    /// Instagram numeric id.
    public var id: String?
    public var isPrivate: Bool
    public init(username: String, name: String? = nil, avatar: URL? = nil, id: String? = nil, isPrivate: Bool = false) {
        self.username = username; self.name = name; self.avatar = avatar; self.id = id; self.isPrivate = isPrivate
    }
}

public struct StoryEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var item: MediaItem
    public var date: Date?
    public init(id: String, item: MediaItem, date: Date? = nil) { self.id = id; self.item = item; self.date = date }
}

public struct Highlight: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var cover: URL?
    public var count: Int?
    /// Snapchat ships highlight snaps inside the profile page; Instagram loads them on demand (nil).
    public var entries: [StoryEntry]?
    public init(id: String, title: String, cover: URL? = nil, count: Int? = nil, entries: [StoryEntry]? = nil) {
        self.id = id; self.title = title; self.cover = cover; self.count = count; self.entries = entries
    }
}

public struct StoryFeed: Equatable, Sendable {
    public var user: StoryUser
    public var entries: [StoryEntry]
    public var highlights: [Highlight]
    public var notice: String?
    public init(user: StoryUser, entries: [StoryEntry], highlights: [Highlight] = [], notice: String? = nil) {
        self.user = user; self.entries = entries; self.highlights = highlights; self.notice = notice
    }
}

public enum StoryError: Error, LocalizedError, Equatable {
    case loginRequired
    case sessionExpired
    case privateAccount
    case notFound
    case rateLimited
    case unsupported(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .loginRequired: return "Instagram stories need you to sign in with your own account (Stories tab › Sign in to Instagram)."
        case .sessionExpired: return "Your Instagram sign-in expired. Sign in again in the Stories tab."
        case .privateAccount: return "This account is private. You can only save stories from private accounts you follow."
        case .notFound: return "No account with that username."
        case .rateLimited: return "Too many requests right now. Wait a minute and try again."
        case .unsupported(let s): return s
        case .failed(let s): return s
        }
    }
}

// MARK: - story links

public enum StoryLink: Equatable {
    case instagramStories(username: String, mediaID: String?)
    case instagramHighlight(id: String)
    case snapchatProfile(username: String)
    case tiktokProfile(username: String)

    public static func parse(_ url: URL) -> StoryLink? {
        let parts = url.path.split(separator: "/").map(String.init)
        switch LinkDetector.platform(of: url) {
        case .instagram:
            if parts.first == "stories", parts.count >= 2 {
                if parts[1] == "highlights", parts.count >= 3, parts[2].allSatisfy(\.isNumber) { return .instagramHighlight(id: parts[2]) }
                let media = parts.count >= 3 && parts[2].allSatisfy(\.isNumber) ? parts[2] : nil
                return .instagramStories(username: parts[1], mediaID: media)
            }
            // shared highlight: instagram.com/s/<base64("highlight:ID")>
            if parts.first == "s", parts.count >= 2, let id = decodeHighlightToken(parts[1]) { return .instagramHighlight(id: id) }
            return nil
        case .snapchat:
            if parts.first == "add", parts.count >= 2 { return .snapchatProfile(username: parts[1]) }
            if let f = parts.first, f.hasPrefix("@"), parts.count == 1 { return .snapchatProfile(username: String(f.dropFirst())) }
            if let f = parts.first, f.hasPrefix("@"), parts.count >= 2, parts[1] == "story" { return .snapchatProfile(username: String(f.dropFirst())) }
            return nil
        case .tiktok:
            if let f = parts.first, f.hasPrefix("@"), parts.count == 2, parts[1] == "story" { return .tiktokProfile(username: String(f.dropFirst())) }
            return nil
        default:
            return nil
        }
    }

    /// Instagram stories can't be fetched without the user's own session, which only the main app can read (Keychain).
    public var isInstagram: Bool {
        switch self {
        case .instagramStories, .instagramHighlight: return true
        default: return false
        }
    }

    static func decodeHighlightToken(_ token: String) -> String? {
        var b = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b), let s = String(data: d, encoding: .utf8) else { return nil }
        let id = s.replacingOccurrences(of: "highlight:", with: "")
        return !id.isEmpty && id.allSatisfy(\.isNumber) ? id : nil
    }

    public static func cleanUsername(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = LinkDetector.firstURL(in: s), let first = u.path.split(separator: "/").first {
            s = String(first)
            if s == "stories" || s == "add", u.path.split(separator: "/").count >= 2 { s = String(u.path.split(separator: "/")[1]) }
        }
        while s.hasPrefix("@") { s.removeFirst() }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased()
    }

    public static func isValidUsername(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 40 && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" } && s.allSatisfy(\.isASCII)
    }
}

// MARK: - parsers

public enum StoryParsers {
    // MARK: Instagram (web / mobile JSON)

    /// `feed/reels_media` (dict or array form) and `feed/user/<id>/story` (`reel`) responses.
    public static func instagramReels(_ data: Data) -> [String: [StoryEntry]] {
        guard let o = Parsers.json(data) as? [String: Any] else { return [:] }
        var reels: [[String: Any]] = []
        if let d = o["reels"] as? [String: Any] { reels += d.values.compactMap { $0 as? [String: Any] } }
        if let a = o["reels_media"] as? [[String: Any]] { reels += a }
        if let r = o["reel"] as? [String: Any] { reels.append(r) }
        var out: [String: [StoryEntry]] = [:]
        for r in reels {
            let id = (r["id"] as? String) ?? String(Parsers.int(r["id"]) ?? 0)
            let items = (r["items"] as? [[String: Any]] ?? []).compactMap(instagramItem)
            if !items.isEmpty { out[id] = items }
        }
        return out
    }

    static func instagramItem(_ m: [String: Any]) -> StoryEntry? {
        let pk = (m["pk"] as? String) ?? (m["id"] as? String).map { $0.components(separatedBy: "_").first ?? $0 } ?? String(Parsers.int(m["pk"]) ?? 0)
        let date = Parsers.int(m["taken_at"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let candidates = ((m["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]] ?? [])
            .sorted { (Parsers.int($0["width"]) ?? 0) > (Parsers.int($1["width"]) ?? 0) }
        let thumb = Parsers.url(candidates.last?["url"]) ?? Parsers.url(candidates.first?["url"])
        let isVideo = Parsers.int(m["media_type"]) == 2 || m["video_versions"] != nil
        if isVideo {
            let vids = (m["video_versions"] as? [[String: Any]] ?? [])
                .sorted { (Parsers.int($0["width"]) ?? 0) * (Parsers.int($0["height"]) ?? 0) > (Parsers.int($1["width"]) ?? 0) * (Parsers.int($1["height"]) ?? 0) }
            if let v = vids.first, let u = Parsers.url(v["url"]) {
                return StoryEntry(id: pk, item: MediaItem(kind: .video, url: u, thumbnail: thumb, width: Parsers.int(v["width"]), height: Parsers.int(v["height"])), date: date)
            }
        }
        if let best = candidates.first, let u = Parsers.url(best["url"]) {
            return StoryEntry(id: pk, item: MediaItem(kind: .photo, url: u, thumbnail: thumb, width: Parsers.int(best["width"]), height: Parsers.int(best["height"])), date: date)
        }
        return nil
    }

    public static func instagramReelOwner(_ data: Data) -> StoryUser? {
        guard let o = Parsers.json(data) as? [String: Any] else { return nil }
        var reels: [[String: Any]] = []
        if let d = o["reels"] as? [String: Any] { reels += d.values.compactMap { $0 as? [String: Any] } }
        if let a = o["reels_media"] as? [[String: Any]] { reels += a }
        if let r = o["reel"] as? [String: Any] { reels.append(r) }
        guard let u = reels.first?["user"] as? [String: Any], let name = u["username"] as? String else { return nil }
        return StoryUser(username: name, name: u["full_name"] as? String, avatar: Parsers.url(u["profile_pic_url"]),
                         id: (u["pk"] as? String) ?? Parsers.int(u["pk"]).map(String.init), isPrivate: (u["is_private"] as? Bool) ?? false)
    }

    public static func instagramProfile(_ data: Data) -> StoryUser? {
        guard let o = Parsers.json(data) as? [String: Any] else { return nil }
        let u = ((o["data"] as? [String: Any])?["user"] as? [String: Any]) ?? (o["user"] as? [String: Any])
        guard let u, let name = u["username"] as? String, let id = (u["id"] as? String) ?? (u["pk"] as? String) ?? Parsers.int(u["pk"]).map(String.init) else { return nil }
        return StoryUser(username: name, name: u["full_name"] as? String, avatar: Parsers.url(u["profile_pic_url_hd"]) ?? Parsers.url(u["profile_pic_url"]),
                         id: id, isPrivate: (u["is_private"] as? Bool) ?? false)
    }

    public static func instagramTray(_ data: Data) -> [Highlight] {
        guard let o = Parsers.json(data) as? [String: Any] else { return [] }
        return (o["tray"] as? [[String: Any]] ?? []).compactMap { t in
            guard let rawID = t["id"] as? String else { return nil }
            let id = rawID.replacingOccurrences(of: "highlight:", with: "")
            let cover = ((t["cover_media"] as? [String: Any])?["cropped_image_version"] as? [String: Any])?["url"]
            return Highlight(id: id, title: (t["title"] as? String) ?? "", cover: Parsers.url(cover), count: Parsers.int(t["media_count"]))
        }
    }

    /// Error message Instagram puts in JSON bodies.
    public static func instagramMessage(_ data: Data) -> String? {
        (Parsers.json(data) as? [String: Any])?["message"] as? String
    }

    // MARK: Snapchat (public profile page __NEXT_DATA__)

    public static func snapchatProfile(_ html: String, username: String) -> StoryFeed? {
        guard let raw = Parsers.firstMatch(html, pattern: #"<script id="__NEXT_DATA__"[^>]*>(.*?)</script>"#, dotAll: true),
              let root = Parsers.json(Data(raw.utf8)) as? [String: Any],
              let pp = (root["props"] as? [String: Any])?["pageProps"] as? [String: Any],
              let profile = pp["userProfile"] as? [String: Any] else { return nil }
        let info = (profile["publicProfileInfo"] as? [String: Any]) ?? (profile["userInfo"] as? [String: Any]) ?? [:]
        let user = StoryUser(username: (info["username"] as? String) ?? username,
                             name: (info["title"] as? String) ?? (info["displayName"] as? String),
                             avatar: Parsers.url(info["profilePictureUrl"]))
        let story = (pp["story"] as? [String: Any]).map { snapEntries($0, prefix: "s") } ?? []
        var highlights: [Highlight] = []
        for (i, h) in (pp["curatedHighlights"] as? [[String: Any]] ?? []).enumerated() {
            let entries = snapEntries(h, prefix: "h\(i)")
            if entries.isEmpty { continue }
            let title = ((h["storyTitle"] as? [String: Any])?["value"] as? String) ?? ""
            let hid = ((h["highlightId"] as? [String: Any])?["value"] as? String) ?? "h\(i)"
            let cover = Parsers.url((h["thumbnailUrl"] as? [String: Any])?["value"]) ?? entries.first?.item.thumbnail
            highlights.append(Highlight(id: hid, title: title.isEmpty ? "Highlight \(i + 1)" : title, cover: cover, count: entries.count, entries: entries))
        }
        return StoryFeed(user: user, entries: story, highlights: highlights,
                         notice: story.isEmpty ? "No story is up right now." : nil)
    }

    static func snapEntries(_ story: [String: Any], prefix: String) -> [StoryEntry] {
        (story["snapList"] as? [[String: Any]] ?? []).enumerated().compactMap { i, s in
            guard let urls = s["snapUrls"] as? [String: Any], let media = Parsers.url(urls["mediaUrl"]) else { return nil }
            let kind: MediaKind = Parsers.int(s["snapMediaType"]) == 1 ? .video : .photo
            let thumb = Parsers.url((urls["mediaPreviewUrl"] as? [String: Any])?["value"]) ?? (kind == .photo ? media : nil)
            let ts = Parsers.int((s["timestampInSec"] as? [String: Any])?["value"])
            return StoryEntry(id: "\(prefix)-\(i)", item: MediaItem(kind: kind, url: media, thumbnail: thumb), date: ts.map { Date(timeIntervalSince1970: TimeInterval($0)) })
        }
    }

    // MARK: TikTok (tikwm.com /api/user/story)

    public static func tikwmStories(_ data: Data) -> [StoryEntry] {
        guard let o = Parsers.json(data) as? [String: Any], Parsers.int(o["code"]) == 0,
              let d = o["data"] as? [String: Any], let vids = d["videos"] as? [[String: Any]] else { return [] }
        let base = "https://www.tikwm.com"
        return vids.enumerated().compactMap { i, v in
            let id = (v["video_id"] as? String) ?? (v["id"] as? String) ?? "t\(i)"
            let date = Parsers.int(v["create_time"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
            let cover = Parsers.url(v["origin_cover"], base: base) ?? Parsers.url(v["cover"], base: base)
            if let images = v["images"] as? [Any], let first = images.compactMap({ Parsers.url($0, base: base) }).first {
                return StoryEntry(id: id, item: MediaItem(kind: .photo, url: first, thumbnail: cover), date: date)
            }
            guard let u = Parsers.url(v["hdplay"], base: base) ?? Parsers.url(v["play"], base: base) else { return nil }
            return StoryEntry(id: id, item: MediaItem(kind: .video, url: u, thumbnail: cover), date: date)
        }
    }
}

// MARK: - client

/// Fetches stories. Snapchat and TikTok need no login; Instagram needs the user's own session cookies
/// (kept in the iOS Keychain by the app and passed in here).
public final class StoryClient: @unchecked Sendable {
    public var instagramCookies: String?
    let session: URLSession
    public var log: @Sendable (String) -> Void = { _ in }

    public init(instagramCookies: String? = nil, session: URLSession? = nil) {
        self.instagramCookies = instagramCookies
        if let session { self.session = session } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 25
            c.httpShouldSetCookies = false
            c.httpCookieAcceptPolicy = .never
            self.session = URLSession(configuration: c)
        }
    }

    public var hasInstagramLogin: Bool { !(instagramCookies ?? "").isEmpty }

    // MARK: public API

    public func feed(_ platform: StoryPlatform, username raw: String) async throws -> StoryFeed {
        let username = StoryLink.cleanUsername(raw)
        guard StoryLink.isValidUsername(username) else { throw StoryError.failed("Type a username, like nasa.") }
        switch platform {
        case .instagram: return try await instagramFeed(username)
        case .snapchat: return try await snapchatFeed(username)
        case .tiktok: return try await tiktokFeed(username)
        }
    }

    public func highlightEntries(_ h: Highlight) async throws -> [StoryEntry] {
        if let e = h.entries { return e }
        let (data, resp) = try await instagramGET("https://www.instagram.com/api/v1/feed/reels_media/?reel_ids=highlight:\(h.id)")
        try checkInstagram(data, resp)
        let reels = StoryParsers.instagramReels(data)
        return reels["highlight:\(h.id)"] ?? reels.values.first ?? []
    }

    /// Resolves a shared story link to downloadable items.
    public func resolve(_ link: StoryLink) async throws -> ResolveResult {
        switch link {
        case .instagramStories(let username, let mediaID):
            let feed = try await instagramFeed(username, withHighlights: false)
            var entries = feed.entries
            if let id = mediaID {
                if let hit = entries.first(where: { $0.id == id }) { entries = [hit] }
                else if entries.isEmpty { throw StoryError.failed("That story has expired (stories last 24 hours).") }
                // else: story id not found among current ones -> save the whole current story
            }
            guard !entries.isEmpty else { throw StoryError.failed("@\(username) has no story up right now.") }
            return ResolveResult(items: entries.map(\.item), title: "@\(username) story", source: "instagram story")
        case .instagramHighlight(let id):
            let h = Highlight(id: id, title: "Highlight")
            let entries = try await highlightEntries(h)
            guard !entries.isEmpty else { throw StoryError.failed("Couldn't load that highlight.") }
            return ResolveResult(items: entries.map(\.item), title: "Instagram highlight", source: "instagram highlight")
        case .snapchatProfile(let username):
            let feed = try await snapchatFeed(username)
            guard !feed.entries.isEmpty else { throw StoryError.failed("@\(username) has no public story up right now.") }
            return ResolveResult(items: feed.entries.map(\.item), title: "@\(username) story", source: "snapchat")
        case .tiktokProfile(let username):
            let feed = try await tiktokFeed(username)
            guard !feed.entries.isEmpty else { throw StoryError.failed("@\(username) has no TikTok story up right now.") }
            return ResolveResult(items: feed.entries.map(\.item), title: "@\(username) story", source: "tikwm story")
        }
    }

    // MARK: Instagram

    static let igHeaders = ["X-IG-App-ID": "936619743392459", "X-ASBD-ID": "129477", "X-Requested-With": "XMLHttpRequest",
                            "Referer": "https://www.instagram.com/", "Accept": "*/*"]

    func instagramGET(_ urlString: String) async throws -> (Data, HTTPURLResponse) {
        guard let cookies = instagramCookies, !cookies.isEmpty, let url = URL(string: urlString) else { throw StoryError.loginRequired }
        var r = URLRequest(url: url)
        r.setValue(Resolver.safariUA, forHTTPHeaderField: "User-Agent")
        r.setValue(cookies, forHTTPHeaderField: "Cookie")
        if let csrf = cookies.components(separatedBy: "; ").first(where: { $0.hasPrefix("csrftoken=") })?.dropFirst("csrftoken=".count) {
            r.setValue(String(csrf), forHTTPHeaderField: "X-CSRFToken")
        }
        for (k, v) in Self.igHeaders { r.setValue(v, forHTTPHeaderField: k) }
        let (d, resp) = try await session.data(for: r)
        guard let h = resp as? HTTPURLResponse else { throw StoryError.failed("No response from Instagram.") }
        return (d, h)
    }

    func checkInstagram(_ data: Data, _ resp: HTTPURLResponse) throws {
        let msg = StoryParsers.instagramMessage(data) ?? ""
        if resp.statusCode == 429 || msg.contains("wait a few minutes") { throw StoryError.rateLimited }
        if resp.statusCode == 401 || resp.statusCode == 403 || msg == "login_required" || msg.contains("checkpoint") { throw StoryError.sessionExpired }
        if resp.statusCode == 404 { throw StoryError.notFound }
        if !(200..<300).contains(resp.statusCode) { throw StoryError.failed("Instagram answered HTTP \(resp.statusCode).") }
        // an HTML body means we were bounced to the login page
        if Parsers.looksLikeHTML(data) { throw StoryError.sessionExpired }
    }

    func instagramFeed(_ username: String, withHighlights: Bool = true) async throws -> StoryFeed {
        guard hasInstagramLogin else { throw StoryError.loginRequired }
        let (pd, pr) = try await instagramGET("https://www.instagram.com/api/v1/users/web_profile_info/?username=\(username)")
        try checkInstagram(pd, pr)
        guard let user = StoryParsers.instagramProfile(pd), let uid = user.id else { throw StoryError.notFound }

        let (sd, sr) = try await instagramGET("https://www.instagram.com/api/v1/feed/reels_media/?reel_ids=\(uid)")
        try checkInstagram(sd, sr)
        var entries = StoryParsers.instagramReels(sd)[uid] ?? StoryParsers.instagramReels(sd).values.first ?? []
        if entries.isEmpty, let (d2, r2) = try? await instagramGET("https://www.instagram.com/api/v1/feed/user/\(uid)/story/"), (200..<300).contains(r2.statusCode) {
            entries = StoryParsers.instagramReels(d2).values.first ?? []
        }
        var highlights: [Highlight] = []
        if withHighlights, let (td, tr) = try? await instagramGET("https://www.instagram.com/api/v1/highlights/\(uid)/highlights_tray/"), (200..<300).contains(tr.statusCode) {
            highlights = StoryParsers.instagramTray(td)
        }
        var notice: String?
        if entries.isEmpty {
            notice = user.isPrivate ? "This account is private. You can only see stories from private accounts you follow." : "No story is up right now."
        }
        return StoryFeed(user: user, entries: entries, highlights: highlights, notice: notice)
    }

    // MARK: Snapchat

    func snapchatFeed(_ username: String) async throws -> StoryFeed {
        guard let url = URL(string: "https://www.snapchat.com/@\(username)") else { throw StoryError.notFound }
        var r = URLRequest(url: url)
        r.setValue(Resolver.safariUA, forHTTPHeaderField: "User-Agent")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (d, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw StoryError.notFound }
        guard (200..<300).contains(code) else { throw StoryError.failed("Snapchat answered HTTP \(code).") }
        guard let feed = StoryParsers.snapchatProfile(String(decoding: d, as: UTF8.self), username: username) else {
            throw StoryError.failed("Couldn't read that Snapchat profile.")
        }
        return feed
    }

    // MARK: TikTok

    func tiktokFeed(_ username: String) async throws -> StoryFeed {
        var c = URLComponents(string: "https://www.tikwm.com/api/user/story")!
        c.queryItems = [URLQueryItem(name: "unique_id", value: username)]
        var r = URLRequest(url: c.url!)
        r.setValue(Resolver.safariUA, forHTTPHeaderField: "User-Agent")
        let (d, _) = try await session.data(for: r)
        let entries = StoryParsers.tikwmStories(d)
        return StoryFeed(user: StoryUser(username: username), entries: entries,
                         notice: entries.isEmpty ? "No public TikTok story is up right now (TikTok only shows stories from some accounts)." : nil)
    }
}

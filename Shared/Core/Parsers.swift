import Foundation

/// Pure parsers: JSON / HTML in, media items out. No networking, so they're unit-tested in CI.
public enum Parsers {

    // MARK: helpers

    static func json(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data) }

    static func url(_ any: Any?, base: String? = nil) -> URL? {
        guard var s = any as? String, !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        if s.hasPrefix("//") { s = "https:" + s }
        if s.hasPrefix("/"), let b = base { s = b + s }
        guard s.lowercased().hasPrefix("http") else { return nil }
        return URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
    }

    static func int(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d) }
        if let s = any as? String { return Int(s) }
        return nil
    }

    // MARK: cobalt (github.com/imputnet/cobalt, API v10/v11)

    public enum CobaltOutcome: Equatable {
        case items([MediaItem])
        case error(String)
    }

    public static func cobalt(_ data: Data) -> CobaltOutcome {
        guard let o = json(data) as? [String: Any], let status = o["status"] as? String else {
            return .error("invalid response")
        }
        switch status {
        case "tunnel", "redirect", "stream":
            guard let u = url(o["url"]) else { return .error("no url") }
            let name = (o["filename"] as? String ?? "").lowercased()
            return .items([MediaItem(kind: kindFromFilename(name, fallback: .video), url: u)])
        case "picker":
            var items: [MediaItem] = []
            for p in o["picker"] as? [[String: Any]] ?? [] {
                guard let u = url(p["url"]) else { continue }
                let t = (p["type"] as? String) ?? "photo"
                let kind: MediaKind = t == "video" ? .video : (t == "gif" ? .gif : .photo)
                items.append(MediaItem(kind: kind, url: u, thumbnail: url(p["thumb"])))
            }
            if items.isEmpty, let a = url(o["audio"]) { items.append(MediaItem(kind: .audio, url: a)) }
            return items.isEmpty ? .error("empty picker") : .items(items)
        case "local-processing":
            // v11: server hands back separate tunnels the client must merge.
            let tunnels = (o["tunnel"] as? [String] ?? []).compactMap { url($0) }
            let type = (o["type"] as? String) ?? "merge"
            guard let first = tunnels.first else { return .error("no tunnel") }
            if type == "merge", tunnels.count >= 2 {
                return .items([MediaItem(kind: .video, url: first, audioURL: tunnels[1])])
            }
            let name = ((o["output"] as? [String: Any])?["filename"] as? String ?? "").lowercased()
            return .items([MediaItem(kind: kindFromFilename(name, fallback: type == "audio" ? .audio : .video), url: first)])
        case "error":
            let err = o["error"] as? [String: Any]
            return .error((err?["code"] as? String) ?? "error")
        default:
            return .error("status \(status)")
        }
    }

    static func kindFromFilename(_ name: String, fallback: MediaKind) -> MediaKind {
        let ext = (name as NSString).pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "webp", "heic"].contains(ext) { return .photo }
        if ext == "gif" { return .gif }
        if ["mp3", "m4a", "ogg", "opus", "wav"].contains(ext) { return .audio }
        if ["mp4", "mov", "webm", "mkv"].contains(ext) { return .video }
        return fallback
    }

    /// Request body for cobalt.
    public static func cobaltBody(url: URL, quality: Quality) -> [String: Any] {
        [
            "url": url.absoluteString,
            "videoQuality": quality.cobaltValue,
            "youtubeVideoCodec": "h264",
            "downloadMode": "auto",
            "filenameStyle": "basic",
        ]
    }

    /// Human-readable text for cobalt error codes.
    public static func cobaltMessage(_ code: String) -> String {
        if code.contains("auth") || code.contains("jwt") { return "server needs a key" }
        if code.contains("youtube.login") { return "YouTube blocked this server" }
        if code.contains("rate_exceeded") { return "server busy" }
        if code.contains("content.post.private") || code.contains("private") { return "post is private" }
        if code.contains("age") { return "age-restricted" }
        if code.contains("fetch.empty") { return "nothing found" }
        if code.contains("fetch.fail") { return "couldn't reach the site" }
        if code.contains("link.unsupported") || code.contains("service.unsupported") { return "site not supported" }
        return code
    }

    // MARK: TikTok via tikwm.com (free, no key)

    public static func tikwm(_ data: Data, quality: Quality = .best) -> ResolveResult? {
        guard let o = json(data) as? [String: Any], int(o["code"]) == 0, let d = o["data"] as? [String: Any] else { return nil }
        let base = "https://www.tikwm.com"
        let title = d["title"] as? String
        let cover = url(d["origin_cover"], base: base) ?? url(d["cover"], base: base)
        if let images = d["images"] as? [Any], !images.isEmpty {
            let items = images.compactMap { url($0, base: base) }.map { MediaItem(kind: .photo, url: $0) }
            if !items.isEmpty { return ResolveResult(items: items, title: title, source: "tikwm") }
        }
        let hd = url(d["hdplay"], base: base)
        let sd = url(d["play"], base: base)
        let pick: URL?
        if let q = quality.maxHeight, q <= 720 { pick = sd ?? hd } else { pick = hd ?? sd }
        guard let v = pick else { return nil }
        return ResolveResult(items: [MediaItem(kind: .video, url: v, thumbnail: cover)], title: title, source: "tikwm")
    }

    // MARK: X / Twitter via api.fxtwitter.com and api.vxtwitter.com

    public static func fxtwitter(_ data: Data, quality: Quality = .best) -> ResolveResult? {
        guard let o = json(data) as? [String: Any], let t = o["tweet"] as? [String: Any] else { return nil }
        let media = (t["media"] as? [String: Any])?["all"] as? [[String: Any]] ?? []
        var items: [MediaItem] = []
        for m in media {
            let type = m["type"] as? String ?? ""
            if type == "photo" {
                guard let u = url(m["url"]) else { continue }
                items.append(MediaItem(kind: .photo, url: twitterOriginal(u), width: int(m["width"]), height: int(m["height"])))
            } else if type == "video" || type == "gif" {
                var best = url(m["url"])
                var bestH = int(m["height"]) ?? 0
                // pick highest bitrate mp4 within the height limit
                let formats = (m["formats"] as? [[String: Any]] ?? m["variants"] as? [[String: Any]] ?? [])
                let mp4s = formats.filter { ($0["container"] as? String) == "mp4" || ($0["content_type"] as? String) == "video/mp4" }
                if !mp4s.isEmpty {
                    let scored = mp4s.compactMap { f -> (URL, Int, Int)? in
                        guard let u = url(f["url"]) else { return nil }
                        return (u, int(f["bitrate"]) ?? 0, heightFromTwitterURL(u))
                    }
                    let allowed = scored.filter { quality.maxHeight == nil || $0.2 == 0 || $0.2 <= quality.maxHeight! }
                    if let top = (allowed.isEmpty ? scored : allowed).max(by: { $0.1 < $1.1 }) { best = top.0; bestH = top.2 }
                }
                guard let u = best else { continue }
                items.append(MediaItem(kind: type == "gif" ? .gif : .video, url: u, thumbnail: url(m["thumbnail_url"]),
                                       width: int(m["width"]), height: bestH == 0 ? int(m["height"]) : bestH))
            }
        }
        guard !items.isEmpty else { return nil }
        return ResolveResult(items: items, title: t["text"] as? String, source: "fxtwitter")
    }

    public static func vxtwitter(_ data: Data) -> ResolveResult? {
        guard let o = json(data) as? [String: Any] else { return nil }
        var items: [MediaItem] = []
        for m in o["media_extended"] as? [[String: Any]] ?? [] {
            guard let u = url(m["url"]) else { continue }
            let type = m["type"] as? String ?? ""
            let kind: MediaKind = type == "video" ? .video : (type == "gif" ? .gif : .photo)
            items.append(MediaItem(kind: kind, url: kind == .photo ? twitterOriginal(u) : u, thumbnail: url(m["thumbnail_url"])))
        }
        guard !items.isEmpty else { return nil }
        return ResolveResult(items: items, title: o["text"] as? String, source: "vxtwitter")
    }

    /// pbs.twimg.com photos: ask for the original resolution.
    static func twitterOriginal(_ u: URL) -> URL {
        guard u.host == "pbs.twimg.com", var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u }
        var q = (c.queryItems ?? []).filter { $0.name != "name" }
        if !q.contains(where: { $0.name == "format" }) {
            let ext = u.pathExtension.isEmpty ? "jpg" : u.pathExtension
            q.append(URLQueryItem(name: "format", value: ext))
            c.path = (c.path as NSString).deletingPathExtension
        }
        q.append(URLQueryItem(name: "name", value: "orig"))
        c.queryItems = q
        return c.url ?? u
    }

    static func heightFromTwitterURL(_ u: URL) -> Int {
        // .../vid/avc1/1280x720/xxx.mp4
        for p in u.pathComponents {
            let wh = p.split(separator: "x")
            if wh.count == 2, let w = Int(wh[0]), let h = Int(wh[1]) { return min(w, h) }
        }
        return 0
    }

    // MARK: Instagram embed page (instagram.com/p/<code>/embed/captioned/)

    public static func instagramEmbed(_ html: String) -> ResolveResult? {
        if let ctx = embeddedJSONString(html, key: "contextJSON"),
           let o = json(Data(ctx.utf8)) as? [String: Any],
           let gql = o["gql_data"] as? [String: Any],
           let sm = gql["shortcode_media"] as? [String: Any] {
            var items: [MediaItem] = []
            let children = ((sm["edge_sidecar_to_children"] as? [String: Any])?["edges"] as? [[String: Any]] ?? []).compactMap { $0["node"] as? [String: Any] }
            for n in children.isEmpty ? [sm] : children {
                let dims = n["dimensions"] as? [String: Any]
                let thumb = url(n["display_url"])
                if (n["is_video"] as? Bool) == true, let v = url(n["video_url"]) {
                    items.append(MediaItem(kind: .video, url: v, thumbnail: thumb, width: int(dims?["width"]), height: int(dims?["height"])))
                } else if let img = bestDisplayResource(n) ?? thumb {
                    items.append(MediaItem(kind: .photo, url: img, width: int(dims?["width"]), height: int(dims?["height"])))
                }
            }
            if !items.isEmpty {
                let caption = (((sm["edge_media_to_caption"] as? [String: Any])?["edges"] as? [[String: Any]])?.first?["node"] as? [String: Any])?["text"] as? String
                return ResolveResult(items: items, title: caption, source: "instagram embed")
            }
        }
        // Fallback: raw "video_url" strings in the page.
        let videos = unescapedMatches(html, pattern: #"\\?"video_url\\?"\s*:\s*\\?"(https:[^"]+?)\\?""#)
        if !videos.isEmpty {
            return ResolveResult(items: videos.map { MediaItem(kind: .video, url: $0) }, source: "instagram embed")
        }
        // Single photo embeds render an <img class="EmbeddedMediaImage" src=...>
        if let img = firstMatch(html, pattern: #"class="EmbeddedMediaImage"[^>]*src="([^"]+)""#).flatMap({ url(htmlUnescape($0)) }) {
            return ResolveResult(items: [MediaItem(kind: .photo, url: img)], source: "instagram embed")
        }
        return nil
    }

    static func bestDisplayResource(_ n: [String: Any]) -> URL? {
        let res = n["display_resources"] as? [[String: Any]] ?? []
        let best = res.max { (int($0["config_width"]) ?? 0) < (int($1["config_width"]) ?? 0) }
        return url(best?["src"])
    }

    /// Finds `"key":"<json string>"` in HTML and returns the decoded string value.
    static func embeddedJSONString(_ html: String, key: String) -> String? {
        guard let raw = firstMatch(html, pattern: "\"\(key)\":\"((?:\\\\.|[^\"\\\\])*)\"") else { return nil }
        guard let data = "\"\(raw)\"".data(using: .utf8),
              let s = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String else { return nil }
        return s
    }

    // MARK: Reddit (.json)

    public static func reddit(_ data: Data) -> ResolveResult? {
        guard let arr = json(data) as? [Any],
              let listing = arr.first as? [String: Any],
              let children = (listing["data"] as? [String: Any])?["children"] as? [[String: Any]],
              var post = children.first?["data"] as? [String: Any] else { return nil }
        if let cross = (post["crosspost_parent_list"] as? [[String: Any]])?.first { post = cross }
        let title = post["title"] as? String
        var items: [MediaItem] = []

        // gallery
        if (post["is_gallery"] as? Bool) == true, let meta = post["media_metadata"] as? [String: Any] {
            let order = ((post["gallery_data"] as? [String: Any])?["items"] as? [[String: Any]] ?? []).compactMap { $0["media_id"] as? String }
            for id in order.isEmpty ? Array(meta.keys).sorted() : order {
                guard let m = meta[id] as? [String: Any], let s = m["s"] as? [String: Any] else { continue }
                if let mp4 = url(s["mp4"]) { items.append(MediaItem(kind: .gif, url: mp4)); continue }
                if let u = url(s["u"]) ?? url(s["gif"]) { items.append(MediaItem(kind: .photo, url: u, width: int(s["x"]), height: int(s["y"]))) }
            }
        }
        // native video
        let rv = ((post["secure_media"] as? [String: Any])?["reddit_video"] as? [String: Any])
            ?? ((post["media"] as? [String: Any])?["reddit_video"] as? [String: Any])
            ?? (((post["preview"] as? [String: Any])?["reddit_video_preview"]) as? [String: Any])
        if items.isEmpty, let rv = rv, let v = url(rv["fallback_url"]) {
            let isGif = (rv["is_gif"] as? Bool) == true
            let audio = isGif ? [] : redditAudioCandidates(v)
            items.append(MediaItem(kind: isGif ? .gif : .video, url: v, audioURL: audio.first, audioFallbacks: Array(audio.dropFirst()),
                                   thumbnail: url(post["thumbnail"]), width: int(rv["width"]), height: int(rv["height"])))
        }
        // single image / gif link
        if items.isEmpty, let dest = url(post["url_overridden_by_dest"]) ?? url(post["url"]) {
            let ext = dest.pathExtension.lowercased()
            if ["jpg", "jpeg", "png", "webp"].contains(ext) { items.append(MediaItem(kind: .photo, url: dest)) }
            else if ext == "gif" {
                let mp4 = url((((post["preview"] as? [String: Any])?["images"] as? [[String: Any]])?.first?["variants"] as? [String: Any]).flatMap { ($0["mp4"] as? [String: Any])?["source"] as? [String: Any] }?["url"])
                items.append(MediaItem(kind: .gif, url: mp4 ?? dest))
            } else if ["mp4", "mov"].contains(ext) { items.append(MediaItem(kind: .video, url: dest)) }
            else if ext == "gifv" { items.append(MediaItem(kind: .video, url: dest.deletingPathExtension().appendingPathExtension("mp4"))) }
        }
        guard !items.isEmpty else { return nil }
        return ResolveResult(items: items, title: title, source: "reddit")
    }

    /// v.redd.it/<id>/DASH_720.mp4 -> possible audio streams (Reddit renamed them over the years).
    public static func redditAudioCandidates(_ video: URL) -> [URL] {
        guard var c = URLComponents(url: video, resolvingAgainstBaseURL: false) else { return [] }
        c.query = nil
        c.fragment = nil
        var dir = (c.path as NSString).deletingLastPathComponent
        if !dir.hasSuffix("/") { dir += "/" }
        return ["DASH_AUDIO_128.mp4", "DASH_AUDIO_64.mp4", "DASH_audio.mp4", "audio"].compactMap { name in
            c.path = dir + name
            return c.url
        }
    }

    // MARK: YouTube InnerTube /player response

    public static func youtubePlayer(_ data: Data, quality: Quality = .best) -> ResolveResult? {
        guard let o = json(data) as? [String: Any] else { return nil }
        let status = (o["playabilityStatus"] as? [String: Any])?["status"] as? String
        guard status == nil || status == "OK", let sd = o["streamingData"] as? [String: Any] else { return nil }
        let title = (o["videoDetails"] as? [String: Any])?["title"] as? String
        let maxH = quality.maxHeight ?? 4320
        // "p" value = short side, so vertical Shorts (1080x1920) count as 1080p
        func h(_ f: [String: Any]) -> Int {
            let hh = int(f["height"]) ?? 0, ww = int(f["width"]) ?? 0
            return ww > 0 && hh > 0 ? min(ww, hh) : hh
        }
        func mime(_ f: [String: Any]) -> String { (f["mimeType"] as? String) ?? "" }

        let progressive = (sd["formats"] as? [[String: Any]] ?? [])
            .filter { mime($0).hasPrefix("video/mp4") && url($0["url"]) != nil && h($0) <= maxH }
            .max { h($0) < h($1) }
        let adaptive = sd["adaptiveFormats"] as? [[String: Any]] ?? []
        let video = adaptive
            .filter { mime($0).hasPrefix("video/mp4") && mime($0).contains("avc1") && url($0["url"]) != nil && h($0) <= maxH }
            .max { (h($0), int($0["bitrate"]) ?? 0) < (h($1), int($1["bitrate"]) ?? 0) }
        let audio = adaptive
            .filter { mime($0).hasPrefix("audio/mp4") && url($0["url"]) != nil && ($0["isDrc"] as? Bool) != true }
            .max { (int($0["bitrate"]) ?? 0) < (int($1["bitrate"]) ?? 0) }
        let thumb = (((o["videoDetails"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last.flatMap { url($0["url"]) }

        if let v = video, let a = audio, h(v) > (progressive.map(h) ?? 0), let vu = url(v["url"]), let au = url(a["url"]) {
            return ResolveResult(items: [MediaItem(kind: .video, url: vu, audioURL: au, thumbnail: thumb, width: int(v["width"]), height: h(v))],
                                 title: title, source: "youtube")
        }
        if let p = progressive, let pu = url(p["url"]) {
            return ResolveResult(items: [MediaItem(kind: .video, url: pu, thumbnail: thumb, width: int(p["width"]), height: h(p))], title: title, source: "youtube")
        }
        return nil
    }

    // MARK: Vimeo player config

    public static func vimeoConfig(_ data: Data, quality: Quality = .best) -> ResolveResult? {
        guard let o = json(data) as? [String: Any],
              let files = ((o["request"] as? [String: Any])?["files"] as? [String: Any]) else { return nil }
        let prog = files["progressive"] as? [[String: Any]] ?? []
        let maxH = quality.maxHeight ?? 10000
        let ok = prog.filter { (int($0["height"]) ?? 0) <= maxH }
        guard let best = (ok.isEmpty ? prog : ok).max(by: { (int($0["height"]) ?? 0) < (int($1["height"]) ?? 0) }), let u = url(best["url"]) else { return nil }
        let title = (o["video"] as? [String: Any])?["title"] as? String
        return ResolveResult(items: [MediaItem(kind: .video, url: u, height: int(best["height"]))], title: title, source: "vimeo")
    }

    // MARK: Generic HTML (og: tags + known JSON keys used by Facebook, Snapchat, Pinterest, Threads...)

    public static func htmlMedia(_ html: String, pageURL: URL? = nil, allowPhotos: Bool = true) -> ResolveResult? {
        var videos: [URL] = []
        var photos: [URL] = []
        func addV(_ u: URL?) {
            guard let u = u, !videos.contains(u), !u.absoluteString.hasPrefix("blob:"), !isStreamPlaylist(u) else { return }
            videos.append(u)
        }
        func addP(_ u: URL?) { if let u = u, !photos.contains(u), !isPlaceholderImage(u) { photos.append(u) } }

        // Known high-quality keys first (order = preference).
        let videoKeys = ["browser_native_hd_url", "playable_url_quality_hd", "hd_src_no_ratelimit", "hd_src",
                         "browser_native_sd_url", "playable_url", "sd_src", "mediaUrl", "contentUrl", "video_url", "videoUrl"]
        for key in videoKeys {
            for u in unescapedMatches(html, pattern: "\\\\?\"\(key)\\\\?\"\\s*:\\s*\\\\?\"(https?:[^\"]+?)\\\\?\"") where looksLikeVideo(u) || key.contains("hd") || key.contains("sd") || key == "mediaUrl" || key.contains("playable") {
                addV(u)
            }
        }
        // Pinterest video variants: prefer 720p/ highest.
        let pins = unescapedMatches(html, pattern: #"(https://v1\.pinimg\.com/videos/[^"\s\\]+?\.mp4)"#)
        let sortedPins = pins.sorted { pinRank($0) > pinRank($1) }
        if let p = sortedPins.first { addV(p) }

        // og / twitter meta
        for prop in ["og:video:secure_url", "og:video:url", "og:video", "twitter:player:stream"] {
            for v in metaContent(html, property: prop) where looksLikeVideoFile(v) { addV(v) }
        }
        if videos.isEmpty {
            let originals = unescapedMatches(html, pattern: #"(https://i\.pinimg\.com/originals/[^"\s\\]+?\.(?:jpg|jpeg|png|gif|webp))"#)
            if let o = originals.first { addP(o) }
            for prop in ["og:image:secure_url", "og:image", "twitter:image", "twitter:image:src"] {
                metaContent(html, property: prop).forEach { addP($0) }
            }
        }
        // <video src> / <source src> rendered by the page (WKWebView path)
        for v in unescapedMatches(html, pattern: #"<(?:video|source)[^>]+src="(https?:[^"]+)""#) where !isStreamPlaylist(v) {
            addV(v)
        }
        if let v = videos.first {
            return ResolveResult(items: [MediaItem(kind: .video, url: v, thumbnail: photos.first)], title: metaContentString(html, property: "og:title"), source: "web page")
        }
        if allowPhotos, let p = photos.first {
            return ResolveResult(items: [MediaItem(kind: LinkDetector.directKind(p) == .gif ? .gif : .photo, url: p)],
                                 title: metaContentString(html, property: "og:title"), source: "web page")
        }
        return nil
    }

    static func pinRank(_ u: URL) -> Int {
        let s = u.absoluteString
        if s.contains("/originals/") { return 5000 }
        if let r = s.range(of: #"/(\d{3,4})p/"#, options: .regularExpression) {
            return Int(s[r].filter(\.isNumber)) ?? 0
        }
        if s.contains("/mc/") { return 100 }
        return 1
    }

    /// HLS/DASH manifests can't be saved to Photos as-is.
    static func isStreamPlaylist(_ u: URL) -> Bool {
        let s = u.absoluteString.lowercased()
        return s.contains(".m3u8") || s.contains(".mpd") || s.contains("mpegurl")
    }

    /// Site logos / default share cards that aren't the post's media.
    static func isPlaceholderImage(_ u: URL) -> Bool {
        let s = u.absoluteString.lowercased()
        return ["default-preview", "/logo", "favicon", "apple-touch-icon", "static.xx.fbcdn.net/rsrc", "/images/branding", "og-default", "default_share"].contains { s.contains($0) }
    }

    /// Stricter than looksLikeVideo: excludes player pages such as player.vimeo.com/video/123.
    static func looksLikeVideoFile(_ u: URL) -> Bool {
        let s = u.absoluteString.lowercased()
        let ext = u.pathExtension.lowercased()
        return ["mp4", "mov", "m4v", "webm"].contains(ext) || s.contains(".mp4") || s.contains("mime_type=video")
    }

    static func looksLikeVideo(_ u: URL) -> Bool {
        let s = u.absoluteString.lowercased()
        return s.contains(".mp4") || s.contains(".mov") || s.contains(".m4v") || s.contains("video") || s.contains("mime_type=video")
    }

    static func metaContent(_ html: String, property: String) -> [URL] {
        let p = NSRegularExpression.escapedPattern(for: property)
        let a = allMatches(html, pattern: "<meta[^>]+(?:property|name)=[\"']\(p)[\"'][^>]*content=[\"']([^\"']+)[\"']")
        let b = allMatches(html, pattern: "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]*(?:property|name)=[\"']\(p)[\"']")
        return (a + b).compactMap { url(htmlUnescape($0)) }
    }

    static func metaContentString(_ html: String, property: String) -> String? {
        let p = NSRegularExpression.escapedPattern(for: property)
        return (firstMatch(html, pattern: "<meta[^>]+(?:property|name)=[\"']\(p)[\"'][^>]*content=[\"']([^\"']*)[\"']")
            ?? firstMatch(html, pattern: "<meta[^>]+content=[\"']([^\"']*)[\"'][^>]*(?:property|name)=[\"']\(p)[\"']")).map(htmlUnescape)
    }

    // MARK: regex utils

    static func firstMatch(_ s: String, pattern: String, dotAll: Bool = false) -> String? {
        allMatches(s, pattern: pattern, limit: 1, dotAll: dotAll).first
    }

    static func allMatches(_ s: String, pattern: String, limit: Int = 50, dotAll: Bool = false) -> [String] {
        var opts: NSRegularExpression.Options = [.caseInsensitive]
        if dotAll { opts.insert(.dotMatchesLineSeparators) }
        guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return [] }
        let ns = s as NSString
        var out: [String] = []
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            guard m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound else { continue }
            out.append(ns.substring(with: m.range(at: 1)))
            if out.count >= limit { break }
        }
        return out
    }

    /// Matches and turns JSON-escaped strings (\/ \u0026 \\u0025) into URLs.
    static func unescapedMatches(_ s: String, pattern: String) -> [URL] {
        var seen = Set<String>()
        return allMatches(s, pattern: pattern).compactMap { raw -> URL? in
            let clean = jsonUnescape(raw)
            guard seen.insert(clean).inserted else { return nil }
            return url(clean)
        }
    }

    public static func jsonUnescape(_ raw: String) -> String {
        var s = raw
        // collapse multiple escaping levels (Instagram double-escapes)
        for _ in 0..<3 {
            let before = s
            s = s.replacingOccurrences(of: "\\\\", with: "\\")
            s = s.replacingOccurrences(of: "\\/", with: "/")
            s = s.replacingOccurrences(of: "\\u0026", with: "&")
            s = s.replacingOccurrences(of: "\\u0025", with: "%")
            s = s.replacingOccurrences(of: "\\u003d", with: "=", options: .caseInsensitive)
            s = s.replacingOccurrences(of: "\\u002F", with: "/", options: .caseInsensitive)
            if s == before { break }
        }
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        while s.hasSuffix("\\") { s.removeLast() }
        return s
    }

    static func htmlUnescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#x2F;", with: "/")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    // MARK: file type sniffing

    /// Picks a file extension from MIME type, then magic bytes, then the URL.
    public static func fileExtension(mime: String?, head: Data, url: URL?, kind: MediaKind) -> String {
        let m = (mime ?? "").lowercased()
        let byMime: [String: String] = ["video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm", "video/x-m4v": "m4v",
                                        "image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp",
                                        "image/heic": "heic", "image/avif": "avif", "audio/mp4": "m4a", "audio/mpeg": "mp3", "audio/x-m4a": "m4a"]
        let b = [UInt8](head.prefix(16))
        if b.count >= 12 {
            if b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70 { // ftyp
                let brand = String(bytes: b[8..<12], encoding: .ascii) ?? ""
                if brand.hasPrefix("heic") || brand.hasPrefix("mif1") || brand.hasPrefix("heix") { return "heic" }
                if brand.hasPrefix("avif") { return "avif" }
                if brand.hasPrefix("qt") { return "mov" }
                if brand.hasPrefix("M4A") { return "m4a" }
                return kind == .audio ? "m4a" : "mp4"
            }
            if b[0] == 0xFF && b[1] == 0xD8 { return "jpg" }
            if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return "png" }
            if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 { return "gif" }
            if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 { return "webp" }
            if b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3 { return "webm" }
            if b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33 { return "mp3" }
        }
        if let e = byMime[m.components(separatedBy: ";").first ?? ""] { return e }
        if let e = url?.pathExtension.lowercased(), LinkDetector.mediaExtensions.contains(e) { return e == "jpeg" ? "jpg" : e }
        switch kind {
        case .video: return "mp4"
        case .photo: return "jpg"
        case .gif: return "gif"
        case .audio: return "m4a"
        }
    }

    /// True when the (sniffed) HTML is an error/login page rather than media.
    public static func looksLikeHTML(_ head: Data) -> Bool {
        let s = String(decoding: head.prefix(64), as: UTF8.self).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return s.hasPrefix("<!doctype") || s.hasPrefix("<html") || s.hasPrefix("{\"") || s.hasPrefix("<?xml")
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Settings the resolver needs (the iOS app stores them in UserDefaults).
public struct ResolverConfig: Codable, Equatable, Sendable {
    /// Public cobalt API instances that work without a key (checked 2026-11-28 via cobalt.directory + curl).
    public static let defaultInstances = ["https://rue-cobalt.xenon.zone", "https://cobaltapi.cjs.nz"]

    public var cobaltInstances: [String]
    /// The user's own cobalt server (self-hosted), tried first.
    public var customServer: String
    /// Optional "Api-Key" for that server.
    public var customKey: String
    public var quality: Quality

    public init(cobaltInstances: [String] = ResolverConfig.defaultInstances, customServer: String = "", customKey: String = "", quality: Quality = .best) {
        self.cobaltInstances = cobaltInstances
        self.customServer = customServer
        self.customKey = customKey
        self.quality = quality
    }

    public static func normalizeServer(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.lowercased().hasPrefix("http") { t = "https://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        guard let u = URL(string: t), u.host != nil else { return nil }
        return t
    }
}

/// Turns a post link into direct media URLs, trying free resolvers in order until one works.
public final class Resolver: @unchecked Sendable {
    public static let appUA = "SaveIt/1.0 (+https://github.com/Bobbykelvin11/saveit-ios)"
    public static let safariUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
    static let vrUA = "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
    static let iosYTUA = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"

    public var config: ResolverConfig
    /// Renders a page in a real browser engine (WKWebView on iOS) and returns its HTML. Last resort.
    public var renderPage: (@Sendable (URL) async -> String?)?
    /// Called when a cobalt instance worked so the app can try it first next time.
    public var onCobaltSuccess: (@Sendable (String) -> Void)?
    public var log: @Sendable (String) -> Void = { _ in }
    /// Carries the user's Instagram session cookies (Keychain) for story links.
    public var storyClient = StoryClient()
    let session: URLSession

    public init(config: ResolverConfig, session: URLSession? = nil) {
        self.config = config
        if let s = session {
            self.session = s
        } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 25
            c.httpCookieAcceptPolicy = .never
            self.session = URLSession(configuration: c)
        }
    }

    typealias Step = (name: String, run: () async throws -> ResolveResult?)

    /// - Parameter skipping: resolver names already tried whose files failed to download.
    public func resolve(_ input: URL, skipping: Set<String> = []) async throws -> ResolveResult {
        var url = input
        if LinkDetector.needsExpansion(url) {
            url = await expand(url)
            log("expanded -> \(url.absoluteString)")
        }
        // Story / highlight / profile-story links go to the story client (Snapchat and TikTok need no login,
        // Instagram needs the user's own session). Its errors are shown as-is (e.g. "sign in to Instagram").
        if let link = StoryLink.parse(url) {
            let r = try await storyClient.resolve(link)
            log("✓ story: \(r.items.count) item(s)")
            return r
        }
        let q = config.quality
        var steps: [Step] = []

        if LinkDetector.isDirectMedia(url) {
            steps.append(("direct", { ResolveResult(items: [MediaItem(kind: LinkDetector.directKind(url), url: url)], source: "direct link") }))
        }
        if let custom = ResolverConfig.normalizeServer(config.customServer) {
            steps.append(("your server", { try await self.cobalt(custom, url: url, key: self.config.customKey) }))
        }
        let cobalts: [Step] = config.cobaltInstances.compactMap(ResolverConfig.normalizeServer).map { base in
            (name: "cobalt \(URL(string: base)?.host ?? base)", run: { try await self.cobalt(base, url: url, key: "") })
        }
        let platform = LinkDetector.platform(of: url)
        // Video-only sites: never fall back to a page's share image.
        let photos = ![.tiktok, .youtube, .snapchat, .vimeo, .twitch, .streamable, .dailymotion, .soundcloud].contains(platform)
        let web: [Step] = [("web page", { try await self.webPage(url, allowPhotos: photos) }),
                           ("browser", { try await self.rendered(url, allowPhotos: photos) })]

        switch platform {
        case .tiktok:
            steps += [("tikwm", { try await self.tikwm(url) })] + cobalts + web
        case .twitter:
            if let id = LinkDetector.tweetID(url) {
                steps += [("fxtwitter", { try await self.fxtwitter(id) }), ("vxtwitter", { try await self.vxtwitter(id) })]
            }
            steps += cobalts
        case .instagram:
            if let code = LinkDetector.instagramShortcode(url) {
                steps.append(("instagram embed", { try await self.instagramEmbed(code) }))
            }
            steps += cobalts + web
        case .reddit:
            if let j = LinkDetector.redditJSONURL(url) {
                steps.append(("reddit json", { try await self.reddit(j) }))
            }
            steps += cobalts + web
        case .youtube:
            steps += cobalts
            if let id = LinkDetector.youtubeID(url) {
                steps += [("youtube (vr)", { try await self.youtube(id, client: .vr) }), ("youtube (ios)", { try await self.youtube(id, client: .ios) })]
            }
        case .vimeo:
            steps += cobalts
            if let id = url.pathComponents.last(where: { !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
                steps.append(("vimeo player", { try await self.vimeo(id) }))
            }
            steps += web
        case .direct:
            break
        default:
            steps += cobalts + web
            steps.append(("probe", { try await self.probeDirect(url) }))
        }

        var errors: [String] = []
        for step in steps where !skipping.contains(step.name) {
            do {
                if var r = try await step.run(), !r.items.isEmpty {
                    log("✓ \(step.name): \(r.items.count) item(s)")
                    r.stepName = step.name
                    return r
                }
                errors.append("\(step.name): nothing found")
            } catch {
                errors.append("\(step.name): \(error.localizedDescription)")
            }
            log("✗ \(errors.last ?? step.name)")
        }
        throw ResolveError.nothingFound(errors.suffix(4).joined(separator: " · "))
    }

    // MARK: networking helpers

    func get(_ url: URL, headers: [String: String] = [:], ua: String = Resolver.safariUA) async throws -> (Data, HTTPURLResponse) {
        var r = URLRequest(url: url)
        r.setValue(ua, forHTTPHeaderField: "User-Agent")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        let (d, resp) = try await session.data(for: r)
        guard let h = resp as? HTTPURLResponse else { throw ResolveError.server("no response") }
        return (d, h)
    }

    func postJSON(_ url: URL, body: [String: Any], headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        let (d, resp) = try await session.data(for: r)
        guard let h = resp as? HTTPURLResponse else { throw ResolveError.server("no response") }
        return (d, h)
    }

    public func expand(_ url: URL) async -> URL {
        if let (_, resp) = try? await get(url), let final = resp.url, final != url { return final }
        return url
    }

    // MARK: resolvers

    func cobalt(_ base: String, url: URL, key: String) async throws -> ResolveResult? {
        guard let api = URL(string: base + "/") else { return nil }
        var headers = ["User-Agent": Resolver.appUA]
        let k = key.trimmingCharacters(in: .whitespaces)
        if !k.isEmpty { headers["Authorization"] = k.contains(" ") ? k : "Api-Key \(k)" }
        let (data, _) = try await postJSON(api, body: Parsers.cobaltBody(url: url, quality: config.quality), headers: headers)
        switch Parsers.cobalt(data) {
        case .items(let items):
            onCobaltSuccess?(base)
            return ResolveResult(items: items, source: "cobalt \(api.host ?? "")")
        case .error(let code):
            throw ResolveError.server(Parsers.cobaltMessage(code))
        }
    }

    func tikwm(_ url: URL) async throws -> ResolveResult? {
        var c = URLComponents(string: "https://www.tikwm.com/api/")!
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "hd", value: "1")]
        let (d, _) = try await get(c.url!)
        return Parsers.tikwm(d, quality: config.quality)
    }

    func fxtwitter(_ id: String) async throws -> ResolveResult? {
        let (d, _) = try await get(URL(string: "https://api.fxtwitter.com/status/\(id)")!, ua: Resolver.appUA)
        return Parsers.fxtwitter(d, quality: config.quality)
    }

    func vxtwitter(_ id: String) async throws -> ResolveResult? {
        let (d, _) = try await get(URL(string: "https://api.vxtwitter.com/i/status/\(id)")!, ua: Resolver.appUA)
        return Parsers.vxtwitter(d)
    }

    func instagramEmbed(_ code: String) async throws -> ResolveResult? {
        let (d, _) = try await get(URL(string: "https://www.instagram.com/p/\(code)/embed/captioned/")!)
        return Parsers.instagramEmbed(String(decoding: d, as: UTF8.self))
    }

    func reddit(_ json: URL) async throws -> ResolveResult? {
        let (d, resp) = try await get(json, ua: "ios:com.bobbymedia.saveit:v1.0 (by /u/saveit_app)")
        guard resp.statusCode == 200 else { throw ResolveError.server("reddit HTTP \(resp.statusCode)") }
        return Parsers.reddit(d)
    }

    enum YTClient { case vr, ios }

    func youtube(_ id: String, client: YTClient) async throws -> ResolveResult? {
        let body: [String: Any]
        let ua: String
        var headers: [String: String] = [:]
        switch client {
        case .vr:
            ua = Resolver.vrUA
            headers["X-YouTube-Client-Name"] = "28"
            headers["X-YouTube-Client-Version"] = "1.65.10"
            body = ["context": ["client": ["clientName": "ANDROID_VR", "clientVersion": "1.65.10", "deviceMake": "Oculus", "deviceModel": "Quest 3",
                                           "androidSdkVersion": 32, "osName": "Android", "osVersion": "12L", "hl": "en", "gl": "US"]],
                    "videoId": id, "contentCheckOk": true, "racyCheckOk": true]
        case .ios:
            ua = Resolver.iosYTUA
            headers["X-YouTube-Client-Name"] = "5"
            headers["X-YouTube-Client-Version"] = "20.10.4"
            body = ["context": ["client": ["clientName": "IOS", "clientVersion": "20.10.4", "deviceMake": "Apple", "deviceModel": "iPhone16,2",
                                           "osName": "iPhone", "osVersion": "18.3.2.22D82", "hl": "en", "gl": "US"]],
                    "videoId": id, "contentCheckOk": true, "racyCheckOk": true]
        }
        headers["User-Agent"] = ua
        let (d, _) = try await postJSON(URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!, body: body, headers: headers)
        if let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let ps = o["playabilityStatus"] as? [String: Any], let st = ps["status"] as? String, st != "OK" {
            throw ResolveError.server((ps["reason"] as? String) ?? st)
        }
        guard var r = Parsers.youtubePlayer(d, quality: config.quality) else { return nil }
        // googlevideo URLs must be fetched with the same client UA
        r.items = r.items.map { var i = $0; i.headers["User-Agent"] = ua; return i }
        return r
    }

    func vimeo(_ id: String) async throws -> ResolveResult? {
        let (d, _) = try await get(URL(string: "https://player.vimeo.com/video/\(id)/config")!, headers: ["Referer": "https://vimeo.com/\(id)"])
        return Parsers.vimeoConfig(d, quality: config.quality)
    }

    func webPage(_ url: URL, allowPhotos: Bool) async throws -> ResolveResult? {
        let (d, resp) = try await get(url)
        if let type = resp.value(forHTTPHeaderField: "Content-Type")?.lowercased(), type.hasPrefix("video/") || type.hasPrefix("image/") {
            return ResolveResult(items: [MediaItem(kind: type.hasPrefix("video/") ? .video : (type.contains("gif") ? .gif : .photo), url: resp.url ?? url)], source: "direct link")
        }
        return Parsers.htmlMedia(String(decoding: d.prefix(3_000_000), as: UTF8.self), pageURL: url, allowPhotos: allowPhotos)
    }

    func rendered(_ url: URL, allowPhotos: Bool) async throws -> ResolveResult? {
        guard let render = renderPage, let html = await render(url) else { return nil }
        return Parsers.htmlMedia(html, pageURL: url, allowPhotos: allowPhotos)
    }

    func probeDirect(_ url: URL) async throws -> ResolveResult? {
        var r = URLRequest(url: url)
        r.httpMethod = "HEAD"
        r.setValue(Resolver.safariUA, forHTTPHeaderField: "User-Agent")
        let (_, resp) = try await session.data(for: r)
        let type = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if type.hasPrefix("video/") { return ResolveResult(items: [MediaItem(kind: .video, url: resp.url ?? url)], source: "direct link") }
        if type.hasPrefix("image/") { return ResolveResult(items: [MediaItem(kind: type.contains("gif") ? .gif : .photo, url: resp.url ?? url)], source: "direct link") }
        return nil
    }

    // MARK: instance discovery

    /// Fetches the community list (instances.cobalt.best) and returns online instances that need no key.
    public func discoverInstances() async -> [String] {
        guard let (d, _) = try? await get(URL(string: "https://instances.cobalt.best/instances.json")!, ua: Resolver.appUA),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
        let good = arr.filter { o in
            (o["online"] as? Bool) == true && ((o["info"] as? [String: Any])?["auth"] as? Bool) != true
        }.sorted { (Parsers.int($0["score"]) ?? 0) > (Parsers.int($1["score"]) ?? 0) }
        return good.compactMap { o in
            guard let api = o["api"] as? String else { return nil }
            return "\((o["protocol"] as? String) ?? "https")://\(api)"
        }
    }
}

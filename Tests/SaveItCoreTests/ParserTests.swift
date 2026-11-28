import XCTest
@testable import SaveItCore

final class ParserTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    // MARK: cobalt

    func testCobaltTunnelAndRedirect() {
        let tunnel = #"{"status":"tunnel","url":"https://rue-cobalt.xenon.zone/tunnel?id=abc&exp=1","filename":"tiktok_scout2015_6718335390845095173.mp4"}"#
        guard case .items(let a) = Parsers.cobalt(Data(tunnel.utf8)) else { return XCTFail() }
        XCTAssertEqual(a.first?.kind, .video)
        XCTAssertEqual(a.first?.url.host, "rue-cobalt.xenon.zone")

        let redirect = #"{"status":"redirect","url":"https://v1.pinimg.com/videos/mc/720p/12/83/f0/1283f06c1c8fa040011cd7231f33f069.mp4","filename":"pinterest_664281013778109217.mp4"}"#
        guard case .items(let b) = Parsers.cobalt(Data(redirect.utf8)) else { return XCTFail() }
        XCTAssertEqual(b.first?.url.lastPathComponent, "1283f06c1c8fa040011cd7231f33f069.mp4")

        let photo = #"{"status":"redirect","url":"https://pbs.twimg.com/media/x.jpg","filename":"twitter_1.jpg"}"#
        guard case .items(let c) = Parsers.cobalt(Data(photo.utf8)) else { return XCTFail() }
        XCTAssertEqual(c.first?.kind, .photo)
    }

    func testCobaltPickerCarousel() {
        let json = #"{"status":"picker","picker":[{"type":"video","url":"https://cdn/1.mp4","thumb":"https://cdn/1.jpg"},{"type":"photo","url":"https://cdn/2.jpg"},{"type":"gif","url":"https://cdn/3.mp4"}]}"#
        guard case .items(let items) = Parsers.cobalt(Data(json.utf8)) else { return XCTFail() }
        XCTAssertEqual(items.map(\.kind), [.video, .photo, .gif])
        XCTAssertEqual(items[0].thumbnail?.absoluteString, "https://cdn/1.jpg")
    }

    func testCobaltLocalProcessingMerge() {
        let json = #"{"status":"local-processing","type":"merge","service":"youtube","tunnel":["https://i/tunnel?id=v","https://i/tunnel?id=a"],"output":{"type":"video/mp4","filename":"youtube_x.mp4"}}"#
        guard case .items(let items) = Parsers.cobalt(Data(json.utf8)) else { return XCTFail() }
        XCTAssertEqual(items.count, 1)
        XCTAssertTrue(items[0].needsMerge)
        XCTAssertEqual(items[0].audioURL?.absoluteString, "https://i/tunnel?id=a")
    }

    func testCobaltErrors() {
        XCTAssertEqual(Parsers.cobalt(Data(#"{"status":"error","error":{"code":"error.api.auth.jwt.missing"}}"#.utf8)), .error("error.api.auth.jwt.missing"))
        XCTAssertEqual(Parsers.cobaltMessage("error.api.auth.jwt.missing"), "server needs a key")
        XCTAssertEqual(Parsers.cobaltMessage("error.api.youtube.login"), "YouTube blocked this server")
        XCTAssertEqual(Parsers.cobalt(Data("<html>".utf8)), .error("invalid response"))
    }

    func testCobaltBody() {
        let b = Parsers.cobaltBody(url: URL(string: "https://youtu.be/jNQXAC9IVRw")!, quality: .best)
        XCTAssertEqual(b["videoQuality"] as? String, "max")
        XCTAssertEqual(b["youtubeVideoCodec"] as? String, "h264")
        XCTAssertEqual(Parsers.cobaltBody(url: URL(string: "https://a.b")!, quality: .p720)["videoQuality"] as? String, "720")
    }

    // MARK: TikTok

    func testTikwmRealVideo() throws {
        let r = try XCTUnwrap(Parsers.tikwm(try fixture("tikwm_video.json")))
        XCTAssertEqual(r.items.count, 1)
        XCTAssertEqual(r.items[0].kind, .video)
        XCTAssertTrue(r.items[0].url.absoluteString.contains("tiktokcdn"))
        XCTAssertNotNil(r.items[0].thumbnail)
        XCTAssertEqual(r.source, "tikwm")
    }

    func testTikwmPhotoSlideshowAndRelative() throws {
        let json = #"{"code":0,"msg":"success","data":{"id":"1","title":"pics","play":"/video/media/play/1.mp4","images":["https://p16/1.jpeg","https://p16/2.jpeg","https://p16/3.jpeg"]}}"#
        let r = try XCTUnwrap(Parsers.tikwm(Data(json.utf8)))
        XCTAssertEqual(r.items.map(\.kind), [.photo, .photo, .photo])

        let rel = #"{"code":0,"data":{"play":"/video/media/play/1.mp4","hdplay":"/video/media/hdplay/1.mp4"}}"#
        XCTAssertEqual(Parsers.tikwm(Data(rel.utf8))?.items.first?.url.absoluteString, "https://www.tikwm.com/video/media/hdplay/1.mp4")
        XCTAssertNil(Parsers.tikwm(Data(#"{"code":-1,"msg":"Url parsing is failed!"}"#.utf8)))
    }

    // MARK: X

    func testFxTwitterPicksHighestBitrate() throws {
        let r = try XCTUnwrap(Parsers.fxtwitter(try fixture("fxtwitter_video.json")))
        XCTAssertEqual(r.items.count, 1)
        XCTAssertTrue(r.items[0].url.absoluteString.contains("1920x1080"), r.items[0].url.absoluteString)
        let q720 = try XCTUnwrap(Parsers.fxtwitter(try fixture("fxtwitter_video.json"), quality: .p720))
        XCTAssertTrue(q720.items[0].url.absoluteString.contains("1280x720"), q720.items[0].url.absoluteString)
    }

    func testFxTwitterPhotosAreOriginalSize() throws {
        let json = #"{"code":200,"tweet":{"text":"two pics","media":{"all":[{"type":"photo","url":"https://pbs.twimg.com/media/GAbc.jpg","width":4096,"height":2048},{"type":"photo","url":"https://pbs.twimg.com/media/GDef.png"}]}}}"#
        let r = try XCTUnwrap(Parsers.fxtwitter(Data(json.utf8)))
        XCTAssertEqual(r.items.count, 2)
        XCTAssertEqual(r.items[0].url.absoluteString, "https://pbs.twimg.com/media/GAbc?format=jpg&name=orig")
        XCTAssertEqual(r.items[1].url.absoluteString, "https://pbs.twimg.com/media/GDef?format=png&name=orig")
        XCTAssertNil(Parsers.fxtwitter(Data(#"{"code":404,"message":"NOT_FOUND"}"#.utf8)))
    }

    func testVxTwitter() throws {
        let r = try XCTUnwrap(Parsers.vxtwitter(try fixture("vxtwitter_video.json")))
        XCTAssertEqual(r.items.first?.kind, .video)
        XCTAssertTrue(r.items[0].url.absoluteString.hasPrefix("https://video.twimg.com/"))
    }

    // MARK: Instagram

    func testInstagramEmbedCarouselReal() throws {
        let html = String(decoding: try fixture("ig_embed_sidecar.html"), as: UTF8.self)
        let r = try XCTUnwrap(Parsers.instagramEmbed(html))
        XCTAssertEqual(r.items.count, 3)
        XCTAssertTrue(r.items.allSatisfy { $0.kind == .video })
        XCTAssertTrue(r.items[0].url.absoluteString.contains(".mp4"))
        XCTAssertFalse(r.items[0].url.absoluteString.contains("\\"))
    }

    func testInstagramEmbedSinglePhotoImgTag() throws {
        let html = #"<div><img class="EmbeddedMediaImage" alt="x" src="https://scontent.cdninstagram.com/v/t51/123_n.jpg?stp=dst&amp;_nc_ht=x" /></div>"#
        let r = try XCTUnwrap(Parsers.instagramEmbed(html))
        XCTAssertEqual(r.items.first?.kind, .photo)
        XCTAssertEqual(r.items.first?.url.absoluteString, "https://scontent.cdninstagram.com/v/t51/123_n.jpg?stp=dst&_nc_ht=x")
    }

    // MARK: Reddit

    func testRedditVideoWithAudio() throws {
        let json = #"[{"kind":"Listing","data":{"children":[{"kind":"t3","data":{"title":"clip","thumbnail":"https://b.thumbs.redditmedia.com/t.jpg","secure_media":{"reddit_video":{"fallback_url":"https://v.redd.it/abc123/DASH_720.mp4?source=fallback","width":1280,"height":720,"is_gif":false}}}}]}},{}]"#
        let r = try XCTUnwrap(Parsers.reddit(Data(json.utf8)))
        XCTAssertEqual(r.items.count, 1)
        XCTAssertEqual(r.items[0].kind, .video)
        XCTAssertEqual(r.items[0].audioURL?.absoluteString, "https://v.redd.it/abc123/DASH_AUDIO_128.mp4")
        XCTAssertEqual(r.items[0].audioFallbacks.count, 3)
    }

    func testRedditGalleryInOrder() throws {
        let json = #"[{"data":{"children":[{"data":{"title":"g","is_gallery":true,"gallery_data":{"items":[{"media_id":"b"},{"media_id":"a"}]},"media_metadata":{"a":{"s":{"u":"https://preview.redd.it/a.jpg?width=1&amp;s=x","x":1000,"y":800}},"b":{"s":{"u":"https://preview.redd.it/b.jpg"}}}}}]}}]"#
        let r = try XCTUnwrap(Parsers.reddit(Data(json.utf8)))
        XCTAssertEqual(r.items.map { $0.url.lastPathComponent }, ["b.jpg", "a.jpg"])
        XCTAssertEqual(r.items[1].url.absoluteString, "https://preview.redd.it/a.jpg?width=1&s=x")
    }

    func testRedditImage() throws {
        let json = #"[{"data":{"children":[{"data":{"title":"pic","url_overridden_by_dest":"https://i.redd.it/xyz.jpeg"}}]}}]"#
        XCTAssertEqual(Parsers.reddit(Data(json.utf8))?.items.first?.kind, .photo)
    }

    // MARK: YouTube

    func testYouTubePrefersAdaptiveHD() throws {
        let json = #"""
        {"playabilityStatus":{"status":"OK"},"videoDetails":{"title":"Me at the zoo"},
         "streamingData":{"formats":[{"itag":18,"mimeType":"video/mp4; codecs=\"avc1.42001E, mp4a.40.2\"","width":640,"height":360,"url":"https://rr.googlevideo.com/18"}],
          "adaptiveFormats":[
            {"itag":137,"mimeType":"video/mp4; codecs=\"avc1.640028\"","width":1920,"height":1080,"bitrate":4000000,"url":"https://rr.googlevideo.com/137"},
            {"itag":136,"mimeType":"video/mp4; codecs=\"avc1.4d401f\"","width":1280,"height":720,"bitrate":2000000,"url":"https://rr.googlevideo.com/136"},
            {"itag":248,"mimeType":"video/webm; codecs=\"vp9\"","width":1920,"height":1080,"bitrate":3000000,"url":"https://rr.googlevideo.com/248"},
            {"itag":140,"mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","bitrate":130000,"url":"https://rr.googlevideo.com/140"},
            {"itag":140,"mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","bitrate":131000,"isDrc":true,"url":"https://rr.googlevideo.com/140drc"},
            {"itag":251,"mimeType":"audio/webm; codecs=\"opus\"","bitrate":160000,"url":"https://rr.googlevideo.com/251"}]}}
        """#
        let best = try XCTUnwrap(Parsers.youtubePlayer(Data(json.utf8)))
        XCTAssertEqual(best.items[0].url.lastPathComponent, "137")
        XCTAssertEqual(best.items[0].audioURL?.lastPathComponent, "140")
        let q720 = try XCTUnwrap(Parsers.youtubePlayer(Data(json.utf8), quality: .p720))
        XCTAssertEqual(q720.items[0].url.lastPathComponent, "136")
        let q480 = try XCTUnwrap(Parsers.youtubePlayer(Data(json.utf8), quality: .p480))
        XCTAssertEqual(q480.items[0].url.lastPathComponent, "18")
        XCTAssertNil(q480.items[0].audioURL)
    }

    func testYouTubeVerticalShortCountsAs1080() throws {
        let json = #"{"streamingData":{"adaptiveFormats":[{"mimeType":"video/mp4; codecs=\"avc1\"","width":1080,"height":1920,"url":"https://g/v"},{"mimeType":"audio/mp4","bitrate":1,"url":"https://g/a"}]}}"#
        XCTAssertEqual(Parsers.youtubePlayer(Data(json.utf8), quality: .p1080)?.items.first?.url.lastPathComponent, "v")
    }

    func testYouTubeLoginRequired() {
        XCTAssertNil(Parsers.youtubePlayer(Data(#"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"#.utf8)))
    }

    // MARK: HTML

    func testFacebookStyleHTML() throws {
        let html = #"<script>{"browser_native_sd_url":"https:\/\/video.xx.fbcdn.net\/v\/sd.mp4?a=1\u0026b=2","browser_native_hd_url":"https:\/\/video.xx.fbcdn.net\/v\/hd.mp4?a=1\u0026b=2"}</script>"#
        let r = try XCTUnwrap(Parsers.htmlMedia(html))
        XCTAssertEqual(r.items[0].url.absoluteString, "https://video.xx.fbcdn.net/v/hd.mp4?a=1&b=2")
    }

    func testOpenGraphVideoAndImage() throws {
        let v = #"<head><meta property="og:image" content="https://cdn/x.jpg"><meta property="og:video:secure_url" content="https://cdn/x.mp4?a=1&amp;b=2"></head>"#
        XCTAssertEqual(Parsers.htmlMedia(v)?.items.first?.url.absoluteString, "https://cdn/x.mp4?a=1&b=2")
        let p = #"<meta content="https://cdn/photo.png" property="og:image" /><meta property="og:title" content="Nice &amp; pic">"#
        let r = try XCTUnwrap(Parsers.htmlMedia(p))
        XCTAssertEqual(r.items.first?.kind, .photo)
        XCTAssertEqual(r.title, "Nice & pic")
    }

    func testSnapchatAndPinterestHTML() throws {
        let snap = #"<script id="__NEXT_DATA__">{"props":{"pageProps":{"story":{"snapList":[{"snapUrls":{"mediaUrl":"https://cf-st.sc-cdn.net/d/abc.27.IRZXSOY?mo=x\u0026uc=46"}}]}}}}</script>"#
        XCTAssertEqual(Parsers.htmlMedia(snap)?.items.first?.url.host, "cf-st.sc-cdn.net")
        let pin = #"{"V_HLSV4":{"url":"https://v1.pinimg.com/videos/iht/hls/a.m3u8"},"V_720P":{"url":"https://v1.pinimg.com/videos/mc/720p/12/83/f0/a.mp4"},"V_480P":{"url":"https://v1.pinimg.com/videos/mc/480p/12/83/f0/a.mp4"}}"#
        XCTAssertEqual(Parsers.htmlMedia(pin)?.items.first?.url.absoluteString, "https://v1.pinimg.com/videos/mc/720p/12/83/f0/a.mp4")
    }

    func testRenderedVideoTagIgnoresBlob() {
        let html = #"<video src="blob:https://x/1"></video><video><source src="https://cdn.site/v/clip.mp4" type="video/mp4"></video>"#
        XCTAssertEqual(Parsers.htmlMedia(html)?.items.first?.url.absoluteString, "https://cdn.site/v/clip.mp4")
        XCTAssertNil(Parsers.htmlMedia("<html><body>nothing</body></html>"))
    }

    // MARK: Vimeo

    func testVimeoProgressive() {
        let json = #"{"video":{"title":"t"},"request":{"files":{"progressive":[{"height":360,"url":"https://v/360.mp4"},{"height":1080,"url":"https://v/1080.mp4"},{"height":720,"url":"https://v/720.mp4"}]}}}"#
        XCTAssertEqual(Parsers.vimeoConfig(Data(json.utf8))?.items.first?.url.lastPathComponent, "1080.mp4")
        XCTAssertEqual(Parsers.vimeoConfig(Data(json.utf8), quality: .p720)?.items.first?.url.lastPathComponent, "720.mp4")
    }

    // MARK: file sniffing

    func testFileExtensionSniffing() {
        let mp4 = Data([0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D, 0, 0, 0, 0])
        XCTAssertEqual(Parsers.fileExtension(mime: "application/octet-stream", head: mp4, url: nil, kind: .video), "mp4")
        let jpg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Parsers.fileExtension(mime: nil, head: jpg, url: nil, kind: .photo), "jpg")
        let webp = Data("RIFF\0\0\0\0WEBPVP8 ".utf8)
        XCTAssertEqual(Parsers.fileExtension(mime: nil, head: webp, url: nil, kind: .photo), "webp")
        XCTAssertEqual(Parsers.fileExtension(mime: "image/png", head: Data(), url: nil, kind: .photo), "png")
        XCTAssertEqual(Parsers.fileExtension(mime: nil, head: Data(), url: URL(string: "https://a/b.JPEG"), kind: .photo), "jpg")
        XCTAssertEqual(Parsers.fileExtension(mime: nil, head: Data(), url: nil, kind: .video), "mp4")
        XCTAssertTrue(Parsers.looksLikeHTML(Data("<!DOCTYPE html><html>".utf8)))
        XCTAssertFalse(Parsers.looksLikeHTML(jpg))
    }

    func testJSONUnescape() {
        XCTAssertEqual(Parsers.jsonUnescape(#"https:\\\/\\\/a.com\\\/x.mp4?a=1\\u0026b=%3D"#), "https://a.com/x.mp4?a=1&b=%3D")
    }
}

final class HTMLGuardTests: XCTestCase {
    func testIgnoresPlayerPagesPlaylistsAndPlaceholders() {
        let vimeo = #"<meta property="og:video:url" content="https://player.vimeo.com/video/76979871?h=8272103f6e"><meta property="og:image" content="https://i.vimeocdn.com/video/452001751-1280x720.jpg">"#
        XCTAssertNil(Parsers.htmlMedia(vimeo, allowPhotos: false))
        let bsky = #"<meta property="og:video" content="https://video.bsky.app/watch/x/playlist.m3u8">"#
        XCTAssertNil(Parsers.htmlMedia(bsky, allowPhotos: false))
        let snap = #"<meta property="og:image" content="https://www.snapchat.com/images/default-preview/facebook.png"/>"#
        XCTAssertNil(Parsers.htmlMedia(snap))
    }

    func testCobaltBodyHasNoRemovedFields() {
        let b = Parsers.cobaltBody(url: URL(string: "https://x.com/a/status/1")!, quality: .best)
        XCTAssertNil(b["twitterGif"])
        XCTAssertEqual(Set(b.keys), ["url", "videoQuality", "youtubeVideoCodec", "downloadMode", "filenameStyle"])
    }
}

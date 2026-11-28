import XCTest
@testable import SaveItCore

final class LinkDetectorTests: XCTestCase {
    func testFindsLinkInsideShareText() {
        let text = "Check out this video! https://vm.tiktok.com/ZN8upn3R9/ #fyp"
        XCTAssertEqual(LinkDetector.firstURL(in: text)?.absoluteString, "https://vm.tiktok.com/ZN8upn3R9/")
    }

    func testInstagramShareText() {
        let text = "https://www.instagram.com/reel/C2x1Hh2Me6X/?igsh=MWQ1ZGUxMzBkMA=="
        let u = LinkDetector.firstURL(in: text)
        XCTAssertEqual(u.map(LinkDetector.platform), .instagram)
        XCTAssertEqual(u.flatMap(LinkDetector.instagramShortcode), "C2x1Hh2Me6X")
    }

    func testBareDomainsGetHttps() {
        XCTAssertEqual(LinkDetector.firstURL(in: "look youtu.be/dQw4w9WgXcQ lol")?.absoluteString, "https://youtu.be/dQw4w9WgXcQ")
        XCTAssertEqual(LinkDetector.firstURL(in: "www.reddit.com/r/pics")?.absoluteString, "https://www.reddit.com/r/pics")
        XCTAssertEqual(LinkDetector.firstURL(in: "x.com/SpaceX/status/1732824684683784516")?.absoluteString, "https://x.com/SpaceX/status/1732824684683784516")
    }

    func testTrailingPunctuationTrimmed() {
        XCTAssertEqual(LinkDetector.firstURL(in: "(see https://x.com/a/status/123).")?.absoluteString, "https://x.com/a/status/123")
        XCTAssertEqual(LinkDetector.firstURL(in: "\"https://example.com/a.mp4\",")?.absoluteString, "https://example.com/a.mp4")
        XCTAssertEqual(LinkDetector.firstURL(in: "https://en.wikipedia.org/wiki/Foo_(bar)")?.absoluteString, "https://en.wikipedia.org/wiki/Foo_(bar)")
    }

    func testMultipleLinksDeduped() {
        let u = LinkDetector.urls(in: "a https://a.com/1 b https://a.com/1 c https://b.com/2")
        XCTAssertEqual(u.map(\.absoluteString), ["https://a.com/1", "https://b.com/2"])
    }

    func testNoLink() {
        XCTAssertNil(LinkDetector.firstURL(in: "hello there, no link"))
        XCTAssertNil(LinkDetector.firstURL(in: ""))
    }

    func testPlatforms() {
        let cases: [(String, Platform)] = [
            ("https://www.tiktok.com/@scout2015/video/6718335390845095173", .tiktok),
            ("https://vt.tiktok.com/ZSabc/", .tiktok),
            ("https://www.instagram.com/p/BQ0eAlwhDrw/", .instagram),
            ("https://twitter.com/freethenipple/status/643211948184596480", .twitter),
            ("https://x.com/SpaceX/status/1732824684683784516", .twitter),
            ("https://fixupx.com/SpaceX/status/1", .twitter),
            ("https://www.youtube.com/watch?v=jNQXAC9IVRw", .youtube),
            ("https://youtu.be/jNQXAC9IVRw", .youtube),
            ("https://m.youtube.com/shorts/tPEE9ZwTmy0", .youtube),
            ("https://www.facebook.com/watch/?v=10153231379946729", .facebook),
            ("https://fb.watch/abc/", .facebook),
            ("https://www.reddit.com/r/videos/comments/6rrwyj/that_small_heart_attack/", .reddit),
            ("https://v.redd.it/abc", .reddit),
            ("https://www.pinterest.com/pin/664281013778109217/", .pinterest),
            ("https://pin.it/abc", .pinterest),
            ("https://www.pinterest.co.uk/pin/1/", .pinterest),
            ("https://www.snapchat.com/spotlight/W7_EDlXW", .snapchat),
            ("https://vimeo.com/76979871", .vimeo),
            ("https://www.threads.net/@zuck/post/abc", .threads),
            ("https://bsky.app/profile/bsky.app/post/3l3vgf77uco2g", .bluesky),
            ("https://cdn.example.com/files/clip.MP4?token=1", .direct),
            ("https://example.com/photo.webp", .direct),
            ("https://example.com/article", .other),
            ("https://notyoutube.com/watch?v=jNQXAC9IVRw", .other),
        ]
        for (s, p) in cases {
            XCTAssertEqual(LinkDetector.platform(of: URL(string: s)!), p, s)
        }
    }

    func testYouTubeIDs() {
        let cases: [(String, String?)] = [
            ("https://www.youtube.com/watch?v=jNQXAC9IVRw&t=4s", "jNQXAC9IVRw"),
            ("https://youtu.be/jNQXAC9IVRw?si=xyz", "jNQXAC9IVRw"),
            ("https://www.youtube.com/shorts/tPEE9ZwTmy0", "tPEE9ZwTmy0"),
            ("https://www.youtube.com/embed/jNQXAC9IVRw", "jNQXAC9IVRw"),
            ("https://www.youtube.com/live/jNQXAC9IVRw?feature=share", "jNQXAC9IVRw"),
            ("https://music.youtube.com/watch?v=jNQXAC9IVRw&list=x", "jNQXAC9IVRw"),
            ("https://www.youtube.com/@channel", nil),
            ("https://www.youtube.com/watch?v=short", nil),
        ]
        for (s, id) in cases { XCTAssertEqual(LinkDetector.youtubeID(URL(string: s)!), id, s) }
        XCTAssertTrue(LinkDetector.isYouTubeShort(URL(string: "https://www.youtube.com/shorts/tPEE9ZwTmy0")!))
    }

    func testTweetAndShortcode() {
        XCTAssertEqual(LinkDetector.tweetID(URL(string: "https://x.com/SpaceX/status/1732824684683784516?s=46&t=abc")!), "1732824684683784516")
        XCTAssertEqual(LinkDetector.tweetID(URL(string: "https://twitter.com/i/web/status/123/photo/1")!), "123")
        XCTAssertNil(LinkDetector.tweetID(URL(string: "https://x.com/SpaceX")!))
        XCTAssertEqual(LinkDetector.instagramShortcode(URL(string: "https://www.instagram.com/someuser/reel/DAbc_12-x/")!), "DAbc_12-x")
        XCTAssertEqual(LinkDetector.instagramShortcode(URL(string: "https://instagram.com/tv/CWqAgUZgCku")!), "CWqAgUZgCku")
        XCTAssertTrue(LinkDetector.isInstagramStory(URL(string: "https://www.instagram.com/stories/user/123/")!))
    }

    func testExpansionAndRedditJSON() {
        XCTAssertTrue(LinkDetector.needsExpansion(URL(string: "https://www.reddit.com/r/funny/s/AbCdEf")!))
        XCTAssertTrue(LinkDetector.needsExpansion(URL(string: "https://pin.it/1a2b3c")!))
        XCTAssertFalse(LinkDetector.needsExpansion(URL(string: "https://www.reddit.com/r/funny/comments/abc/title/")!))
        XCTAssertEqual(LinkDetector.redditJSONURL(URL(string: "https://old.reddit.com/r/videos/comments/6rrwyj/that_small_heart_attack/?utm=1")!)?.absoluteString,
                       "https://www.reddit.com/r/videos/comments/6rrwyj/that_small_heart_attack.json?raw_json=1")
        XCTAssertNil(LinkDetector.redditJSONURL(URL(string: "https://www.reddit.com/r/videos/")!))
    }

    func testDeepLinkRoundTrip() {
        let target = URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw&t=4s")!
        let deep = LinkDetector.deepLink(for: target, quality: .p720)
        XCTAssertEqual(deep.scheme, "saveit")
        let parsed = LinkDetector.parseDeepLink(deep)
        XCTAssertEqual(parsed?.url, target)
        XCTAssertEqual(parsed?.quality, .p720)
        XCTAssertEqual(LinkDetector.parseDeepLink(URL(string: "savit://dl?url=https%3A%2F%2Fvimeo.com%2F76979871")!)?.url.absoluteString, "https://vimeo.com/76979871")
        XCTAssertNil(LinkDetector.parseDeepLink(URL(string: "https://example.com")!))
    }
}

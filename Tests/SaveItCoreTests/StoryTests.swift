import XCTest
@testable import SaveItCore

final class StoryTests: XCTestCase {
    func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: links

    func testInstagramStoryLinks() {
        XCTAssertEqual(StoryLink.parse(URL(string: "https://www.instagram.com/stories/nasa/3403754625760227828/?utm_source=ig_story_item_share&igsh=abc")!),
                       .instagramStories(username: "nasa", mediaID: "3403754625760227828"))
        XCTAssertEqual(StoryLink.parse(URL(string: "https://instagram.com/stories/nasa/")!), .instagramStories(username: "nasa", mediaID: nil))
        XCTAssertEqual(StoryLink.parse(URL(string: "https://www.instagram.com/stories/highlights/17895771137179433/")!), .instagramHighlight(id: "17895771137179433"))
        // shared highlight: base64("highlight:17895771137179433")
        let token = Data("highlight:17895771137179433".utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(StoryLink.parse(URL(string: "https://www.instagram.com/s/\(token)?story_media_id=1&igsh=x")!), .instagramHighlight(id: "17895771137179433"))
        XCTAssertNil(StoryLink.parse(URL(string: "https://www.instagram.com/p/BQ0eAlwhDrw/")!))
        XCTAssertNil(StoryLink.parse(URL(string: "https://www.instagram.com/s/notbase64!!")!))
    }

    func testSnapchatAndTikTokStoryLinks() {
        XCTAssertEqual(StoryLink.parse(URL(string: "https://www.snapchat.com/add/kyliejenner?share_id=x&locale=en-US")!), .snapchatProfile(username: "kyliejenner"))
        XCTAssertEqual(StoryLink.parse(URL(string: "https://www.snapchat.com/@kyliejenner")!), .snapchatProfile(username: "kyliejenner"))
        XCTAssertNil(StoryLink.parse(URL(string: "https://www.snapchat.com/spotlight/W7_EDlXW")!))
        XCTAssertEqual(StoryLink.parse(URL(string: "https://www.tiktok.com/@charlidamelio/story")!), .tiktokProfile(username: "charlidamelio"))
        XCTAssertNil(StoryLink.parse(URL(string: "https://www.tiktok.com/@scout2015/video/6718335390845095173")!))
    }

    func testUsernames() {
        XCTAssertEqual(StoryLink.cleanUsername("  @NASA "), "nasa")
        XCTAssertEqual(StoryLink.cleanUsername("https://www.instagram.com/nasa/?hl=en"), "nasa")
        XCTAssertEqual(StoryLink.cleanUsername("https://www.instagram.com/stories/nasa/123/"), "nasa")
        XCTAssertEqual(StoryLink.cleanUsername("https://www.snapchat.com/add/kyliejenner"), "kyliejenner")
        XCTAssertEqual(StoryLink.cleanUsername("https://www.tiktok.com/@charlidamelio"), "charlidamelio")
        XCTAssertTrue(StoryLink.isValidUsername("kylie_jenner.1"))
        XCTAssertFalse(StoryLink.isValidUsername("bad name"))
        XCTAssertFalse(StoryLink.isValidUsername(""))
    }

    // MARK: Snapchat (real page data trimmed from snapchat.com/@kyliejenner)

    func testSnapchatProfileStoryAndHighlights() throws {
        let feed = try XCTUnwrap(StoryParsers.snapchatProfile(try fixture("snapchat_profile.html"), username: "kyliejenner"))
        XCTAssertEqual(feed.user.username, "kyliejenner")
        XCTAssertEqual(feed.user.name, "King Kylie 👑")
        XCTAssertEqual(feed.entries.count, 3)
        XCTAssertEqual(feed.entries[0].item.kind, .video)
        XCTAssertEqual(feed.entries[1].item.kind, .photo)
        XCTAssertTrue(feed.entries[0].item.url.host == "cf-st.sc-cdn.net")
        XCTAssertNotNil(feed.entries[0].date)
        XCTAssertEqual(feed.highlights.count, 2)
        XCTAssertEqual(feed.highlights[0].title, "my morning <3")
        XCTAssertEqual(feed.highlights[0].entries?.count, 2)
        XCTAssertNil(feed.notice)
    }

    func testSnapchatNoStory() throws {
        let feed = try XCTUnwrap(StoryParsers.snapchatProfile(try fixture("snapchat_nostory.html"), username: "teamsnapchat"))
        XCTAssertEqual(feed.user.name, "Team Snapchat")
        XCTAssertTrue(feed.entries.isEmpty)
        XCTAssertEqual(feed.notice, "No story is up right now.")
        XCTAssertNil(StoryParsers.snapchatProfile("<html>not a profile</html>", username: "x"))
    }

    // MARK: Instagram (response shapes of /api/v1/feed/reels_media, web_profile_info, highlights_tray)

    let igReels = #"""
    {"reels":{"25025320":{"id":"25025320","user":{"pk":"25025320","username":"instagram","full_name":"Instagram","is_private":false,"profile_pic_url":"https://scontent.cdninstagram.com/a.jpg"},
      "items":[
       {"pk":"3403754625760227828","id":"3403754625760227828_25025320","taken_at":1795800000,"media_type":2,
        "image_versions2":{"candidates":[{"width":1080,"height":1920,"url":"https://scontent.cdninstagram.com/big.jpg"},{"width":320,"height":568,"url":"https://scontent.cdninstagram.com/small.jpg"}]},
        "video_versions":[{"type":101,"width":540,"height":960,"url":"https://scontent.cdninstagram.com/v540.mp4"},{"type":102,"width":720,"height":1280,"url":"https://scontent.cdninstagram.com/v720.mp4"}],"video_duration":8.2},
       {"pk":3403754625760227999,"taken_at":1795800100,"media_type":1,
        "image_versions2":{"candidates":[{"width":750,"height":1334,"url":"https://scontent.cdninstagram.com/p750.jpg"},{"width":1080,"height":1920,"url":"https://scontent.cdninstagram.com/p1080.jpg?a=1\u0026b=2"}]}}
      ]}},
     "status":"ok"}
    """#

    func testInstagramReelsParsing() throws {
        let reels = StoryParsers.instagramReels(Data(igReels.utf8))
        let items = try XCTUnwrap(reels["25025320"])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].id, "3403754625760227828")
        XCTAssertEqual(items[0].item.kind, .video)
        XCTAssertEqual(items[0].item.url.lastPathComponent, "v720.mp4")      // biggest video
        XCTAssertEqual(items[0].item.thumbnail?.lastPathComponent, "small.jpg")
        XCTAssertEqual(items[1].item.kind, .photo)
        XCTAssertEqual(items[1].item.url.absoluteString, "https://scontent.cdninstagram.com/p1080.jpg?a=1&b=2")
        XCTAssertEqual(items[1].id, "3403754625760227999")
        XCTAssertNotNil(items[0].date)
        let owner = try XCTUnwrap(StoryParsers.instagramReelOwner(Data(igReels.utf8)))
        XCTAssertEqual(owner.username, "instagram")
        XCTAssertEqual(owner.id, "25025320")
    }

    func testInstagramReelArrayAndUserStoryForms() {
        let arr = #"{"reels_media":[{"id":"7","items":[{"pk":"1","media_type":1,"image_versions2":{"candidates":[{"width":10,"height":10,"url":"https://c/1.jpg"}]}}]}],"status":"ok"}"#
        XCTAssertEqual(StoryParsers.instagramReels(Data(arr.utf8))["7"]?.count, 1)
        let reel = #"{"reel":{"id":9,"items":[{"pk":"2","media_type":1,"image_versions2":{"candidates":[{"width":10,"height":10,"url":"https://c/2.jpg"}]}}]},"status":"ok"}"#
        XCTAssertEqual(StoryParsers.instagramReels(Data(reel.utf8))["9"]?.first?.id, "2")
        XCTAssertTrue(StoryParsers.instagramReels(Data(#"{"reels":{},"status":"ok"}"#.utf8)).isEmpty)
        XCTAssertTrue(StoryParsers.instagramReels(Data("<html>".utf8)).isEmpty)
    }

    func testInstagramProfileAndTray() throws {
        let p = #"{"data":{"user":{"id":"25025320","username":"instagram","full_name":"Instagram","is_private":true,"profile_pic_url":"https://c/p.jpg","profile_pic_url_hd":"https://c/hd.jpg"}},"status":"ok"}"#
        let u = try XCTUnwrap(StoryParsers.instagramProfile(Data(p.utf8)))
        XCTAssertEqual(u.id, "25025320")
        XCTAssertTrue(u.isPrivate)
        XCTAssertEqual(u.avatar?.lastPathComponent, "hd.jpg")
        XCTAssertNil(StoryParsers.instagramProfile(Data(#"{"data":{"user":null}}"#.utf8)))

        let tray = #"{"tray":[{"id":"highlight:17895771137179433","title":"Travel","media_count":12,"cover_media":{"cropped_image_version":{"url":"https://c/cover.jpg"}}},{"id":"highlight:2","title":"","media_count":1}],"status":"ok"}"#
        let hs = StoryParsers.instagramTray(Data(tray.utf8))
        XCTAssertEqual(hs.map(\.id), ["17895771137179433", "2"])
        XCTAssertEqual(hs[0].title, "Travel")
        XCTAssertEqual(hs[0].count, 12)
        XCTAssertNil(hs[0].entries)
        XCTAssertEqual(StoryParsers.instagramMessage(Data(#"{"message":"login_required","status":"fail"}"#.utf8)), "login_required")
    }

    // MARK: TikTok

    func testTikwmStories() {
        let json = #"{"code":0,"msg":"success","data":{"videos":[{"video_id":"7001","create_time":1795800000,"cover":"/cover.jpg","play":"https://v/sd.mp4","hdplay":"https://v/hd.mp4"},{"video_id":"7002","images":["https://i/1.jpeg"]}],"cursor":"0","hasMore":false}}"#
        let e = StoryParsers.tikwmStories(Data(json.utf8))
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0].item.url.lastPathComponent, "hd.mp4")
        XCTAssertEqual(e[0].item.thumbnail?.absoluteString, "https://www.tikwm.com/cover.jpg")
        XCTAssertEqual(e[1].item.kind, .photo)
        XCTAssertTrue(StoryParsers.tikwmStories(Data(#"{"code":0,"data":{"videos":[],"cursor":"0","hasMore":false}}"#.utf8)).isEmpty)
    }

    // MARK: client guards

    func testInstagramNeedsLoginAndValidatesUsername() async {
        let client = StoryClient()
        do { _ = try await client.feed(.instagram, username: "nasa"); XCTFail("should need login") }
        catch { XCTAssertEqual(error as? StoryError, .loginRequired) }
        do { _ = try await client.feed(.snapchat, username: "bad name!"); XCTFail() }
        catch { XCTAssertTrue(error is StoryError) }
        do { _ = try await StoryClient().resolve(.instagramStories(username: "nasa", mediaID: "1")); XCTFail() }
        catch { XCTAssertEqual(error as? StoryError, .loginRequired) }
    }
}

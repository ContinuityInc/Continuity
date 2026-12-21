import XCTest
@testable import ContinuityCore

final class YouTubeURLTests: XCTestCase {

    func testStandardWatchURL() {
        XCTAssertEqual(YouTubeURL.videoID(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testShortURL() {
        XCTAssertEqual(YouTubeURL.videoID(from: "https://youtu.be/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testShortURLWithQuery() {
        let link = YouTubeURL.parse("https://youtu.be/dQw4w9WgXcQ?t=42&list=PLabcdef12345")
        XCTAssertEqual(link?.videoID, "dQw4w9WgXcQ")
        XCTAssertEqual(link?.playlistID, "PLabcdef12345")
    }

    func testShortsURL() {
        XCTAssertEqual(YouTubeURL.videoID(from: "https://www.youtube.com/shorts/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testEmbedURL() {
        XCTAssertEqual(YouTubeURL.videoID(from: "https://www.youtube.com/embed/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testLiveURL() {
        // Finished live streams share their permalink as /live/<id>.
        XCTAssertEqual(YouTubeURL.videoID(from: "https://www.youtube.com/live/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
        XCTAssertEqual(YouTubeURL.videoID(from: "https://youtube.com/live/dQw4w9WgXcQ?feature=share"), "dQw4w9WgXcQ")
    }

    func testNoCookieEmbedURL() {
        // Privacy-enhanced embeds served from youtube-nocookie.com.
        XCTAssertEqual(YouTubeURL.videoID(from: "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testMobileHost() {
        XCTAssertEqual(YouTubeURL.videoID(from: "https://m.youtube.com/watch?v=dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testLegacyVPath() {
        XCTAssertEqual(YouTubeURL.videoID(from: "https://www.youtube.com/v/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testMusicSubdomain() {
        XCTAssertEqual(YouTubeURL.videoID(from: "https://music.youtube.com/watch?v=dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testNoSchemeIsAccepted() {
        XCTAssertEqual(YouTubeURL.videoID(from: "youtube.com/watch?v=dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }

    func testBareVideoID() {
        let link = YouTubeURL.parse("dQw4w9WgXcQ")
        XCTAssertEqual(link?.videoID, "dQw4w9WgXcQ")
        XCTAssertNil(link?.playlistID)
    }

    func testWatchWithPlaylist() {
        let link = YouTubeURL.parse("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLtesting1234567")
        XCTAssertEqual(link?.videoID, "dQw4w9WgXcQ")
        XCTAssertEqual(link?.playlistID, "PLtesting1234567")
    }

    func testPlaylistOnlyURL() {
        let link = YouTubeURL.parse("https://www.youtube.com/playlist?list=PLtesting1234567")
        XCTAssertNil(link?.videoID)
        XCTAssertEqual(link?.playlistID, "PLtesting1234567")
    }

    func testGarbageReturnsNil() {
        XCTAssertNil(YouTubeURL.parse("not a url"))
        XCTAssertNil(YouTubeURL.parse("https://example.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(YouTubeURL.parse(""))
        XCTAssertNil(YouTubeURL.parse("https://www.youtube.com"))
    }

    func testInvalidVideoIDLengthRejected() {
        // 10 chars, not 11.
        XCTAssertNil(YouTubeURL.videoID(from: "https://youtu.be/shortid123"))
        XCTAssertFalse(YouTubeURL.isValidVideoID("tooLongVideoIDxx"))
        XCTAssertTrue(YouTubeURL.isValidVideoID("abc-_123XYZ"))
    }

    /// Liked (`LL`) and Watch Later (`WL`) are 2 chars — below the 10…50 playlist window —
    /// so paste currently returns nil. Tightening to 11 chars would also drop short PL/UU ids.
    func testPlaylistIDLengthWindow() {
        XCTAssertNil(YouTubeURL.playlistID(from: "https://www.youtube.com/playlist?list=LL"))
        XCTAssertNil(YouTubeURL.playlistID(from: "https://www.youtube.com/playlist?list=WL"))
        XCTAssertTrue(YouTubeURL.isValidPlaylistID("PLabcdef12"))          // 10
        XCTAssertFalse(YouTubeURL.isValidPlaylistID("PLabcdef1"))          // 9
        XCTAssertTrue(YouTubeURL.isValidPlaylistID(String(repeating: "P", count: 50)))
        XCTAssertFalse(YouTubeURL.isValidPlaylistID(String(repeating: "P", count: 51)))
        XCTAssertFalse(YouTubeURL.isValidPlaylistID("PLabcdef1é"))         // non-ASCII lookalike
    }

    func testTrimsWhitespaceAndAcceptsWwwYoutuBe() {
        XCTAssertEqual(YouTubeURL.videoID(from: "  \nhttps://youtu.be/dQw4w9WgXcQ  "), "dQw4w9WgXcQ")
        XCTAssertEqual(YouTubeURL.videoID(from: "https://www.youtu.be/dQw4w9WgXcQ"), "dQw4w9WgXcQ")
    }
}

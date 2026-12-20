import XCTest
@testable import ContinuityCore

final class MediaDownloadPolicyTests: XCTestCase {
    func testAllowsYouTubeMediaHosts() {
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("rr1---sn-abc.googlevideo.com"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("www.youtube.com"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("i.ytimg.com"))
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamHost("evil.example"))
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamHost("googlevideo.com.evil.example"))
    }

    func testRequiresHTTPS() {
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamURL(
            URL(string: "https://rr1---sn-abc.googlevideo.com/videoplayback")!))
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamURL(
            URL(string: "http://rr1---sn-abc.googlevideo.com/videoplayback")!))
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamURL(
            URL(string: "https://evil.example/payload")!))
    }

    /// YouTubeKit also emits `youtu.be` redirects and `*.googleusercontent.com` thumbnail /
    /// media URLs. Dropping either from the allowlist breaks download or artwork fetch.
    func testAllowsYoutuBeAndGoogleUserContent() {
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("youtu.be"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("googlevideo.com"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("youtube.com"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("ytimg.com"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("lh3.googleusercontent.com"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("yt3.googleusercontent.com"))
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamHost("googleusercontent.com.evil.example"))
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamHost("not-youtube.com"))
    }

    func testHostMatchingIsCaseInsensitive() {
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("WWW.YouTube.COM"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamHost("RR1---SN-ABC.Googlevideo.COM"))
        XCTAssertTrue(MediaDownloadPolicy.isAllowedStreamURL(
            URL(string: "https://WWW.YOUTUBE.COM/watch")!))
    }

    func testRejectsMissingHostAndNonHTTPSSchemes() {
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamURL(URL(string: "https:///videoplayback")!))
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamURL(URL(string: "ftp://rr1---sn-abc.googlevideo.com/a")!))
        XCTAssertFalse(MediaDownloadPolicy.isAllowedStreamURL(URL(string: "file:///tmp/audio.m4a")!))
    }
}

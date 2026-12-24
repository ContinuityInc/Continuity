import XCTest
@testable import ContinuityCore

final class YouTubeSearchTests: XCTestCase {

    /// Faithful trim of a search page: the ranked results array under
    /// `twoColumnSearchResultsRenderer`, whose first video result should win.
    private let searchHTML = """
    <script>var ytInitialData = {
      "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
        { "itemSectionRenderer": { "contents": [
          { "videoRenderer": { "videoId": "kPa7bsKwL-c", "title": { "runs": [ { "text": "Die With A Smile" } ] } } },
          { "videoRenderer": { "videoId": "dQw4w9WgXcQ", "title": { "runs": [ { "text": "Another result" } ] } } }
        ] } }
      ] } } } }
    };</script>
    """

    func testReturnsTopRankedVideoID() {
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: searchHTML), "kPa7bsKwL-c")
    }

    func testFallsBackToAnyVideoWhenPathChanges() {
        // No twoColumnSearchResultsRenderer path — should still find a videoRenderer anywhere.
        let html = """
        ytInitialData = {"someNewShape":{"stuff":[
          {"videoRenderer":{"videoId":"ZZZZZZZZZZZ"}}
        ]}};
        """
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: html), "ZZZZZZZZZZZ")
    }

    func testReturnsNilWhenNoVideos() {
        XCTAssertNil(YouTubeSearch.firstVideoID(html: "ytInitialData = {\"contents\":{}};"))
        XCTAssertNil(YouTubeSearch.firstVideoID(html: "<html>nothing</html>"))
    }

    // MARK: Page outcome
    //
    // The distinction that matters to ingest: a real-but-empty results page is permanent, while
    // a page with no `ytInitialData` is a bot wall / consent interstitial and must be retried.
    // Collapsing both into `nil` is what failed every song of a fresh Spotify import.

    func testOutcomeFindsTopRankedVideo() {
        XCTAssertEqual(YouTubeSearch.outcome(html: searchHTML), .found("kPa7bsKwL-c"))
    }

    func testOutcomeReportsNoResultsForRealButEmptyPage() {
        XCTAssertEqual(YouTubeSearch.outcome(html: "ytInitialData = {\"contents\":{}};"), .noResults)
    }

    func testOutcomeReportsUnreadableForBotWall() {
        XCTAssertEqual(YouTubeSearch.outcome(html: "<html>nothing</html>"), .unreadable)
    }

    /// The consent interstitial YouTube serves to unrecognised clients: a full HTML page, no
    /// `ytInitialData` anywhere. Must classify as retryable, not "no such song".
    func testOutcomeReportsUnreadableForConsentInterstitial() {
        let consent = """
        <!DOCTYPE html><html><head><title>Before you continue to YouTube</title></head>
        <body><form action="https://consent.youtube.com/save"><button>Accept all</button></form></body></html>
        """
        XCTAssertEqual(YouTubeSearch.outcome(html: consent), .unreadable)
    }

    /// Truncated/garbled JSON is equally unreadable — don't mistake it for an empty result set.
    func testOutcomeReportsUnreadableForMalformedInitialData() {
        XCTAssertEqual(YouTubeSearch.outcome(html: "ytInitialData = {\"contents\": [ broken"), .unreadable)
    }

    func testFirstVideoIDStaysConsistentWithOutcome() {
        for html in [searchHTML, "ytInitialData = {\"contents\":{}};", "<html>nothing</html>"] {
            switch YouTubeSearch.outcome(html: html) {
            case .found(let id): XCTAssertEqual(YouTubeSearch.firstVideoID(html: html), id)
            case .noResults, .unreadable: XCTAssertNil(YouTubeSearch.firstVideoID(html: html))
            }
        }
    }

    // MARK: lockupViewModel search results
    //
    // Playlist pages already shipped lockups in 2026; search still only had `videoRenderer`
    // fixtures. Spotify / Apple Music re-source the top YouTube hit, so a playlist shelf or
    // an 11-char playlist id winning first place would import the wrong recording.

    /// Ranked search rows as lockups: a playlist shelf sits above the actual video.
    private let lockupSearchHTML = """
    <script>var ytInitialData = {
      "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
        { "itemSectionRenderer": { "contents": [
          { "lockupViewModel": {
              "contentId": "PLTHISISNOTA",
              "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST",
              "metadata": { "lockupMetadataViewModel": { "title": { "content": "A playlist shelf" } } }
          } },
          { "lockupViewModel": {
              "contentId": "kPa7bsKwL-c",
              "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
              "metadata": { "lockupMetadataViewModel": { "title": { "content": "Die With A Smile" } } }
          } },
          { "lockupViewModel": {
              "contentId": "dQw4w9WgXcQ",
              "contentType": "LOCKUP_CONTENT_TYPE_VIDEO"
          } }
        ] } }
      ] } } } }
    };</script>
    """

    func testRankedLockupsSkipPlaylistsAndPickFirstVideo() {
        XCTAssertEqual(YouTubeSearch.outcome(html: lockupSearchHTML), .found("kPa7bsKwL-c"))
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: lockupSearchHTML), "kPa7bsKwL-c")
    }

    /// Fallback walk must also skip playlist lockups — `PLAYLISTID1` is 11 chars and would
    /// otherwise pass `isValidVideoID` if `contentType` were ignored.
    func testFallbackFindsLockupVideoWhenRankedPathIsMissing() {
        let html = """
        ytInitialData = {"someNewShape":{"stuff":[
          {"lockupViewModel":{"contentId":"PLAYLISTID1","contentType":"LOCKUP_CONTENT_TYPE_PLAYLIST"}},
          {"lockupViewModel":{"contentId":"ZZZZZZZZZZZ","contentType":"LOCKUP_CONTENT_TYPE_VIDEO"}}
        ]}};
        """
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: html), "ZZZZZZZZZZZ")
    }

    func testRankedLockupsWithOnlyPlaylistsAreNoResults() {
        let html = """
        <script>var ytInitialData = {
          "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
            { "itemSectionRenderer": { "contents": [
              { "lockupViewModel": { "contentId": "PLTHISISNOTA", "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST" } }
            ] } }
          ] } } } }
        };</script>
        """
        XCTAssertEqual(YouTubeSearch.outcome(html: html), .noResults)
    }

    func testInvalidLockupContentIdIsSkipped() {
        let html = """
        <script>var ytInitialData = {
          "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
            { "itemSectionRenderer": { "contents": [
              { "lockupViewModel": { "contentId": "short", "contentType": "LOCKUP_CONTENT_TYPE_VIDEO" } },
              { "lockupViewModel": { "contentId": "kPa7bsKwL-c", "contentType": "LOCKUP_CONTENT_TYPE_VIDEO" } }
            ] } }
          ] } } } }
        };</script>
        """
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: html), "kPa7bsKwL-c")
    }

    // MARK: Multi-section ranked path + richItemRenderer
    //
    // Live results pages put Did-you-mean / ads in the first `itemSectionRenderer` and wrap
    // videos in `richItemRenderer.content`. Ranked lookup must walk every section and still
    // pick the first video — Spotify / Apple Music re-source is "top YouTube hit".

    func testRankedPathSkipsLeadingNonVideoSection() {
        let html = """
        <script>var ytInitialData = {
          "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
            { "itemSectionRenderer": { "contents": [
              { "didYouMeanRenderer": { "correctedQuery": { "simpleText": "die with a smile" } } }
            ] } },
            { "itemSectionRenderer": { "contents": [
              { "videoRenderer": { "videoId": "kPa7bsKwL-c" } },
              { "videoRenderer": { "videoId": "dQw4w9WgXcQ" } }
            ] } }
          ] } } } }
        };</script>
        """
        XCTAssertEqual(YouTubeSearch.outcome(html: html), .found("kPa7bsKwL-c"))
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: html), "kPa7bsKwL-c")
    }

    func testRankedPathUnwrapsRichItemRendererAndKeepsOrder() {
        let html = """
        <script>var ytInitialData = {
          "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
            { "itemSectionRenderer": { "contents": [
              { "richItemRenderer": { "content": { "videoRenderer": { "videoId": "kPa7bsKwL-c" } } } },
              { "richItemRenderer": { "content": { "videoRenderer": { "videoId": "dQw4w9WgXcQ" } } } }
            ] } }
          ] } } } }
        };</script>
        """
        XCTAssertEqual(YouTubeSearch.outcome(html: html), .found("kPa7bsKwL-c"))
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: html), "kPa7bsKwL-c")
    }

    func testRankedPathWithOnlyDidYouMeanAndPlaylistsIsNoResults() {
        let html = """
        <script>var ytInitialData = {
          "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
            { "itemSectionRenderer": { "contents": [
              { "didYouMeanRenderer": { "correctedQuery": { "simpleText": "mix" } } }
            ] } },
            { "itemSectionRenderer": { "contents": [
              { "lockupViewModel": { "contentId": "PLTHISISNOTA", "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST" } }
            ] } }
          ] } } } }
        };</script>
        """
        XCTAssertEqual(YouTubeSearch.outcome(html: html), .noResults)
        XCTAssertNil(YouTubeSearch.firstVideoID(html: html))
    }

    /// A Shorts / "People also search" shelf is a `richSectionRenderer` *before* organic
    /// results. Fallback DFS would take that shelf video (`SHELFVIDEO1` is a valid 11-char
    /// id). Ranked lookup must unwrap `richItemRenderer` in the later `itemSectionRenderer`
    /// and keep the organic hit — otherwise Spotify / Apple Music re-source the wrong song.
    func testRankedRichItemsBeatALeadingShelfVideo() {
        let html = """
        <script>var ytInitialData = {
          "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
            { "richSectionRenderer": { "content": { "richShelfRenderer": { "contents": [
              { "richItemRenderer": { "content": { "videoRenderer": { "videoId": "SHELFVIDEO1" } } } }
            ] } } } },
            { "itemSectionRenderer": { "contents": [
              { "richItemRenderer": { "content": { "lockupViewModel": {
                  "contentId": "kPa7bsKwL-c",
                  "contentType": "LOCKUP_CONTENT_TYPE_VIDEO"
              } } } },
              { "richItemRenderer": { "content": { "videoRenderer": { "videoId": "dQw4w9WgXcQ" } } } }
            ] } }
          ] } } } }
        };</script>
        """
        XCTAssertEqual(YouTubeSearch.outcome(html: html), .found("kPa7bsKwL-c"))
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: html), "kPa7bsKwL-c")
    }

    /// Wrapped playlist lockups must not consume the ranked slot; the next organic
    /// `compactVideoRenderer` (mobile search) is the hit.
    func testRankedRichItemsSkipWrappedPlaylistThenPickCompactVideo() {
        let html = """
        <script>var ytInitialData = {
          "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
            { "itemSectionRenderer": { "contents": [
              { "richItemRenderer": { "content": { "lockupViewModel": {
                  "contentId": "PLTHISISNOTA",
                  "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST"
              } } } },
              { "richItemRenderer": { "content": { "compactVideoRenderer": { "videoId": "kPa7bsKwL-c" } } } }
            ] } }
          ] } } } }
        };</script>
        """
        XCTAssertEqual(YouTubeSearch.firstVideoID(html: html), "kPa7bsKwL-c")
    }

    func testRankedCompactVideoRendererKeepsOrder() {
        let html = """
        <script>var ytInitialData = {
          "contents": { "twoColumnSearchResultsRenderer": { "primaryContents": { "sectionListRenderer": { "contents": [
            { "itemSectionRenderer": { "contents": [
              { "compactVideoRenderer": { "videoId": "kPa7bsKwL-c" } },
              { "compactVideoRenderer": { "videoId": "dQw4w9WgXcQ" } }
            ] } }
          ] } } } }
        };</script>
        """
        XCTAssertEqual(YouTubeSearch.outcome(html: html), .found("kPa7bsKwL-c"))
    }
}

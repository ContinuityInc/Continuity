import XCTest
@testable import ContinuityCore

final class SpotifyURLTests: XCTestCase {

    func testParsesWebPlaylistURL() {
        let link = SpotifyURL.parse("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc123")
        XCTAssertEqual(link, SpotifyLink(kind: .playlist, id: "37i9dQZF1DXcBWIGoYBM5M"))
    }

    func testParsesEmbedURL() {
        let link = SpotifyURL.parse("https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(link, SpotifyLink(kind: .playlist, id: "37i9dQZF1DXcBWIGoYBM5M"))
    }

    func testParsesLocalePrefixedURL() {
        let link = SpotifyURL.parse("https://open.spotify.com/intl-de/album/4aawyAB9vmqN3uQ7FjRGTy")
        XCTAssertEqual(link, SpotifyLink(kind: .album, id: "4aawyAB9vmqN3uQ7FjRGTy"))
    }

    func testParsesURI() {
        XCTAssertEqual(
            SpotifyURL.parse("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"),
            SpotifyLink(kind: .playlist, id: "37i9dQZF1DXcBWIGoYBM5M")
        )
        XCTAssertEqual(
            SpotifyURL.parse("spotify:album:4aawyAB9vmqN3uQ7FjRGTy"),
            SpotifyLink(kind: .album, id: "4aawyAB9vmqN3uQ7FjRGTy")
        )
    }

    func testParsesTrackLinks() {
        let track = SpotifyLink(kind: .track, id: "20jbSiX29FDX4oQxBXyUEi")
        XCTAssertEqual(SpotifyURL.parse("spotify:track:20jbSiX29FDX4oQxBXyUEi"), track)
        XCTAssertEqual(SpotifyURL.parse("https://open.spotify.com/track/20jbSiX29FDX4oQxBXyUEi?si=x"), track)
        XCTAssertFalse(track.isCollection)
        XCTAssertTrue(SpotifyLink(kind: .album, id: "4aawyAB9vmqN3uQ7FjRGTy").isCollection)
    }

    func testRejectsArtistsAndNonSpotify() {
        XCTAssertNil(SpotifyURL.parse("https://open.spotify.com/artist/1HY2Jd0NmPuamShAr6KMms"))
        XCTAssertNil(SpotifyURL.parse("https://example.com/playlist/37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyURL.parse("https://open.spotify.com/playlist/short"))       // bad ID
        XCTAssertNil(SpotifyURL.parse(""))
    }

    func testPlaylistIDHelper() {
        XCTAssertEqual(SpotifyURL.playlistID(from: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"), "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertNil(SpotifyURL.playlistID(from: "spotify:album:4aawyAB9vmqN3uQ7FjRGTy"))   // album, not playlist
    }

    /// Desktop/share sheets still emit `spotify:user:…:playlist:` and old `play.spotify.com`
    /// links. A naive `parts[1]` kind check would reject the user URI and ImportHub can't add it.
    func testParsesUserPlaylistURIAndPlayHost() {
        let playlist = SpotifyLink(kind: .playlist, id: "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(SpotifyURL.parse("spotify:user:spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"), playlist)
        XCTAssertEqual(SpotifyURL.parse("https://play.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"), playlist)
        XCTAssertEqual(
            SpotifyURL.parse("https://open.spotify.com/embed/track/20jbSiX29FDX4oQxBXyUEi"),
            SpotifyLink(kind: .track, id: "20jbSiX29FDX4oQxBXyUEi")
        )
        XCTAssertNil(SpotifyURL.parse("spotify:artist:1HY2Jd0NmPuamShAr6KMms"))
        XCTAssertNil(SpotifyURL.parse("spotify:playlist:short"))
    }
}

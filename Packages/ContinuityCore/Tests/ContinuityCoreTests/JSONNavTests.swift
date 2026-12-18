import XCTest
@testable import ContinuityCore

/// `JSONNav` is the shared tree-walker for scraped YouTube / Spotify / SoundCloud JSON.
/// A broken key walk or bracket scan drops imports across every service, so pin it directly.
final class JSONNavTests: XCTestCase {

    private let tree: [String: Any] = [
        "snippet": [
            "title": "Road Trip",
            "channelTitle": "Me",
            "tags": ["mix", "live"],
        ] as [String: Any],
        "contentDetails": [
            "itemCount": 12,
            "duration": "PT3M33S",
        ] as [String: Any],
        "nested": [
            "items": [
                ["id": "a"],
                ["lockupViewModel": ["contentId": "kPa7bsKwL-c"]],
            ] as [Any],
        ] as [String: Any],
    ]

    func testDictArrayStringWalksKeyChains() {
        XCTAssertEqual(JSONNav.string(tree, ["snippet", "title"]), "Road Trip")
        XCTAssertEqual(JSONNav.dict(tree, ["contentDetails"])?["duration"] as? String, "PT3M33S")
        XCTAssertEqual(JSONNav.array(tree, ["snippet", "tags"]) as? [String], ["mix", "live"])
        XCTAssertNil(JSONNav.string(tree, ["snippet", "missing"]))
        XCTAssertNil(JSONNav.dict(tree, ["snippet", "title"]))
        XCTAssertNil(JSONNav.array(nil, ["snippet"]))
        XCTAssertNil(JSONNav.string(tree, []))
    }

    /// Scraped JSON often stores counts as `NSNumber`. Callers must not start treating those
    /// as strings — YouTube `itemCount` and similar fields would silently go missing.
    func testStringDoesNotCoerceNumbers() {
        XCTAssertNil(JSONNav.string(tree, ["contentDetails", "itemCount"]))
        XCTAssertEqual(
            (JSONNav.dict(tree, ["contentDetails"])?["itemCount"] as? NSNumber)?.intValue,
            12
        )
    }

    func testFirstDictContainingFindsNestedKey() {
        let found = JSONNav.firstDictContaining(tree, key: "contentId")
        XCTAssertEqual(found?["contentId"] as? String, "kPa7bsKwL-c")
        XCTAssertNil(JSONNav.firstDictContaining(tree, key: "nope"))
        XCTAssertNil(JSONNav.firstDictContaining("not a tree", key: "id"))

        let fromArray = JSONNav.firstDictContaining(
            [["skip": 1], ["trackList": ["a"]]] as [Any],
            key: "trackList"
        )
        XCTAssertNotNil(fromArray?["trackList"])
    }

    func testWalkVisitsEveryDictionaryInPreOrder() {
        var titles: [String] = []
        JSONNav.walk(tree) { dict in
            if let title = dict["title"] as? String { titles.append(title) }
        }
        XCTAssertEqual(titles, ["Road Trip"])

        var ids: [String] = []
        JSONNav.walk(tree) { dict in
            if let id = dict["id"] as? String { ids.append(id) }
            if let contentId = dict["contentId"] as? String { ids.append(contentId) }
        }
        XCTAssertEqual(ids, ["a", "kPa7bsKwL-c"])
    }

    /// SoundCloud hydrates `window.__sc_hydration = [ … ]`. Brackets and escaped quotes inside
    /// string values must not end the scan early — that used to truncate the playlist JSON.
    func testBalancedLiteralIgnoresBracketsAndEscapesInsideStrings() {
        let html = """
        prefix __sc_hydration = [{"features":["a]b"],"title":"say \\"hi]\\""},{"id":1}]; trailing {ignored}
        """
        let json = JSONNav.balancedLiteral(
            in: html,
            afterMarker: "__sc_hydration",
            open: "[",
            close: "]"
        )
        XCTAssertEqual(json, #"[{"features":["a]b"],"title":"say \"hi]\""},{"id":1}]"#)

        let parsed = try? JSONSerialization.jsonObject(with: Data(json!.utf8)) as? [Any]
        XCTAssertEqual(parsed?.count, 2)
    }

    func testBalancedLiteralExtractsBracedObject() {
        let html = #"prefix ytInitialData = {"a":{"b":"}"},"c":1} trailing junk {ignored}"#
        XCTAssertEqual(
            JSONNav.balancedLiteral(in: html, afterMarker: "ytInitialData", open: "{", close: "}"),
            #"{"a":{"b":"}"},"c":1}"#
        )
    }

    func testBalancedLiteralNilWhenMarkerOrCloseIsMissing() {
        XCTAssertNil(JSONNav.balancedLiteral(in: "no marker here [1]", afterMarker: "__sc_hydration", open: "[", close: "]"))
        XCTAssertNil(JSONNav.balancedLiteral(in: "__sc_hydration = [1, 2", afterMarker: "__sc_hydration", open: "[", close: "]"))
        XCTAssertNil(JSONNav.balancedLiteral(in: "__sc_hydration = nope", afterMarker: "__sc_hydration", open: "[", close: "]"))
    }
}

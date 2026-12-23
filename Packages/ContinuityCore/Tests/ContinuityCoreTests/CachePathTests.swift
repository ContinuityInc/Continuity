import XCTest
@testable import ContinuityCore

final class CachePathTests: XCTestCase {
    func testSafeFileNames() {
        XCTAssertTrue(CachePath.isSafeFileName("abcd1234.m4a"))
        XCTAssertTrue(CachePath.isSafeFileName("uuid-artwork.jpg"))
        XCTAssertFalse(CachePath.isSafeFileName("../escape.m4a"))
        XCTAssertFalse(CachePath.isSafeFileName("foo/bar.m4a"))
        XCTAssertFalse(CachePath.isSafeFileName("foo\\bar.m4a"))
        XCTAssertFalse(CachePath.isSafeFileName(""))
        XCTAssertFalse(CachePath.isSafeFileName(".."))
        XCTAssertFalse(CachePath.isSafeFileName("."))
        // Windows drive prefixes and embedded NULs used to pass the `/` `\\` `..` checks.
        XCTAssertFalse(CachePath.isSafeFileName("C:escape.m4a"))
        XCTAssertFalse(CachePath.isSafeFileName("foo\0bar.m4a"))
    }

    func testContainerAllowlist() {
        XCTAssertEqual(CachePath.sanitizedContainer("M4A"), "m4a")
        XCTAssertEqual(CachePath.sanitizedContainer("webm"), "webm")
        XCTAssertNil(CachePath.sanitizedContainer("../x"))
        XCTAssertNil(CachePath.sanitizedContainer("exe"))
        XCTAssertEqual(CachePath.coercedContainer("nope"), "m4a")
        XCTAssertEqual(CachePath.sanitizedContainer("  wav\n"), "wav")
    }

    /// Writers (AudioCache / StemCache) collapse every unsafe persisted key onto one
    /// sentinel so a `../` SwiftData value cannot resolve outside the cache directory.
    /// Two corrupt keys colliding on `rejected` is the intended fail-closed behaviour.
    func testSafeCacheKeyCollapsesTraversalOntoRejectedSentinel() {
        XCTAssertEqual(CachePath.safeCacheKey("dQw4w9WgXcQ"), "dQw4w9WgXcQ")
        XCTAssertEqual(CachePath.safeCacheKey("550e8400-e29b-41d4-a716-446655440000"),
                       "550e8400-e29b-41d4-a716-446655440000")
        XCTAssertEqual(CachePath.safeCacheKey("../escape"), CachePath.rejectedFileName)
        XCTAssertEqual(CachePath.safeCacheKey("foo/bar"), CachePath.rejectedFileName)
        XCTAssertEqual(CachePath.safeCacheKey("foo\\bar"), CachePath.rejectedFileName)
        XCTAssertEqual(CachePath.safeCacheKey(""), CachePath.rejectedFileName)
        XCTAssertEqual(CachePath.safeCacheKey(".."), CachePath.rejectedFileName)
        XCTAssertEqual(CachePath.safeCacheKey("C:escape"), CachePath.rejectedFileName)
        XCTAssertEqual(CachePath.safeCacheKey("a\0b"), CachePath.rejectedFileName)
        XCTAssertEqual(CachePath.rejectedFileName, "rejected")
    }

    /// Stem filenames are `<key>-vocals` / `<key>-accompaniment`. Matching anywhere in
    /// the name used to chop a legal YouTube id like `abcd-vocals` (11 chars) down to
    /// `abcd`, so the budget/sweep pass would evict or delete a different track's stems.
    func testStemKeyFromBaseNameIsSuffixOnly() {
        XCTAssertEqual(CachePath.stemKey(fromBaseName: "dQw4w9WgXcQ-vocals"), "dQw4w9WgXcQ")
        XCTAssertEqual(CachePath.stemKey(fromBaseName: "dQw4w9WgXcQ-accompaniment"), "dQw4w9WgXcQ")
        // The bug: first-occurrence / `contains` matching would return "abcd".
        XCTAssertEqual(CachePath.stemKey(fromBaseName: "abcd-vocals-vocals"), "abcd-vocals")
        XCTAssertEqual(CachePath.stemKey(fromBaseName: "xy-accompaniment-accompaniment"),
                       "xy-accompaniment")
        XCTAssertNil(CachePath.stemKey(fromBaseName: "dQw4w9WgXcQ"))
        XCTAssertNil(CachePath.stemKey(fromBaseName: "song-vocals-backup"))
        XCTAssertNil(CachePath.stemKey(fromBaseName: "vocals"))
        XCTAssertNil(CachePath.stemKey(fromBaseName: ""))
        // Exact marker-only name: remainder is empty; callers still run it through safeCacheKey.
        XCTAssertEqual(CachePath.stemKey(fromBaseName: "-vocals"), "")
        XCTAssertEqual(CachePath.safeCacheKey(CachePath.stemKey(fromBaseName: "-vocals") ?? ""),
                       CachePath.rejectedFileName)
    }
}

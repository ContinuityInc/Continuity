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
    }
}

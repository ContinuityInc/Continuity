import XCTest
@testable import ContinuityCore

/// Pins the cleanup / degraded-library guards from PRs #206 and #207. A failed SwiftData
/// fetch used to look like "no tracks" and delete every cached file; an in-memory stand-in
/// for a store that won't open has the same empty-reference shape.
final class OrphanFilePolicyTests: XCTestCase {

    func testFailedFetchDeletesNothing() {
        XCTAssertNil(OrphanFilePolicy.keysToRemove(
            candidates: ["a", "b", "c"], referenced: nil))
        XCTAssertNil(OrphanFilePolicy.keysToRemove(candidates: [], referenced: nil))
    }

    func testEmptySurvivorSetWouldHaveWipedTheLibrary() {
        // This is the bug: `try? fetch` → nil used to become `[]`, so every candidate
        // looked orphaned. With a *successful* empty fetch the set is empty and wiping
        // is correct (the user deleted the last track). The nil path must stay distinct.
        XCTAssertEqual(
            OrphanFilePolicy.keysToRemove(candidates: ["song", "stem"], referenced: []),
            ["song", "stem"]
        )
    }

    func testSharedKeysSurviveAndTrueOrphansAreRemoved() {
        XCTAssertEqual(
            OrphanFilePolicy.keysToRemove(
                candidates: ["keep", "drop", "also-keep"],
                referenced: ["keep", "also-keep", "unrelated"]
            ),
            ["drop"]
        )
        XCTAssertEqual(
            OrphanFilePolicy.keysToRemove(candidates: ["keep"], referenced: ["keep"]),
            []
        )
        XCTAssertEqual(
            OrphanFilePolicy.keysToRemove(candidates: [], referenced: ["keep"]),
            []
        )
    }

    func testDegradedLibraryMustNotSweepOrSeed() {
        XCTAssertFalse(OrphanFilePolicy.shouldSweep(libraryIsDegraded: true))
        XCTAssertFalse(OrphanFilePolicy.shouldSeedSampleLibrary(libraryIsDegraded: true))
        XCTAssertTrue(OrphanFilePolicy.shouldSweep(libraryIsDegraded: false))
        XCTAssertTrue(OrphanFilePolicy.shouldSeedSampleLibrary(libraryIsDegraded: false))
    }
}

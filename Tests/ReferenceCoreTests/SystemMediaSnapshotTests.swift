import XCTest
@testable import ReferenceCore

final class SystemMediaSnapshotTests: XCTestCase {
    func testPlaybackMetadataRetainsCoverComparisonWithoutItsBytes() throws {
        var payload: [String: Any] = [
            "bundleIdentifier": "com.test.player", "title": "Track", "artist": "Artist",
            "contentItemIdentifier": "one", "playing": true, "playbackRate": 1.25,
            "elapsedTimeMicros": 5_000_000, "timestampEpochMicros": 10_000_000,
            "durationMicros": 200_000_000, "artworkData": Data([1, 2, 3, 4]).base64EncodedString()
        ]
        let original = try XCTUnwrap(SystemMediaSnapshot(payload))
        let metadata = original.withoutArtwork()
        XCTAssertEqual(original.artwork, Data([1, 2, 3, 4]))
        XCTAssertNil(metadata.artwork)
        XCTAssertNotNil(original.artworkDigest)
        XCTAssertEqual(original.artworkDigest, metadata.artworkDigest)
        XCTAssertEqual(original.identity, metadata.identity)
        XCTAssertEqual(original.position(at: 14), metadata.position(at: 14))
        payload["artworkData"] = Data([1, 2, 3, 5]).base64EncodedString()
        let changed = try XCTUnwrap(SystemMediaSnapshot(payload))
        XCTAssertNotEqual(changed.artworkDigest, metadata.artworkDigest)
        payload["artworkData"] = "invalid!"
        let invalid = try XCTUnwrap(SystemMediaSnapshot(payload))
        XCTAssertNil(invalid.artwork)
        XCTAssertNil(invalid.artworkDigest)
    }

    func testRevisionPrefersContentItemIdentifier() throws {
        let payload: [String: Any] = ["bundleIdentifier":"com.test.player","title":"Track","artist":"Artist",
            "contentItemIdentifier":"UUID-1","durationMicros":1_000_000,"elapsedTimeMicros":0]
        let snapshot = try XCTUnwrap(SystemMediaSnapshot(payload))
        XCTAssertEqual(snapshot.revisionIdentity, "com.test.player\u{0}UUID-1")
        let plain = try XCTUnwrap(SystemMediaSnapshot(["bundleIdentifier":"com.test.player","title":"Track","artist":"Artist"]))
        XCTAssertEqual(plain.revisionIdentity, plain.identity)
    }
}


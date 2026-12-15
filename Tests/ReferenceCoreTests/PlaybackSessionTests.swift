import Foundation
import XCTest
@testable import ReferenceCore

final class PlaybackSessionTests: XCTestCase {
    private func date(_ epoch: Double) -> Date { Date(timeIntervalSince1970: epoch) }

    private func report(_ elapsed: Double, at epoch: Double = 1000, item: String = "one",
                        playing: Bool = false) -> SystemMediaSnapshot {
        SystemMediaSnapshot([
            "bundleIdentifier": "test.player", "title": "Track", "artist": "Artist",
            "durationMicros": 200_000_000, "contentItemIdentifier": item,
            "timestampEpochMicros": epoch * 1e6, "elapsedTimeMicros": elapsed * 1e6,
            "playing": playing, "artworkData": Data([1, 2, 3]).base64EncodedString()
        ])!
    }

    func testNoSourceCannotSeekOrSample() {
        var session = PlaybackSession()
        XCTAssertNil(session.beginSeek(to: 20, at: date(1000), uptime: 1))
        XCTAssertNil(session.sample(at: date(1000), rate: 1, duration: 200))
        XCTAssertNil(session.expireSeek(at: date(1000), uptime: 10))
        XCTAssertFalse(session.hasPendingSeek)
    }

    func testTimeoutUsesUptimeAndMostRecentUnconfirmedReport() throws {
        var session = PlaybackSession()
        _ = session.receive(report(30), at: date(1000))
        let seek = try XCTUnwrap(session.beginSeek(to: 90, at: date(1000), uptime: 50))
        XCTAssertNil(seek.source.artwork)
        XCTAssertEqual(seek.sample, PlaybackSample(elapsed: 90, sampledAt: date(1000)))
        XCTAssertNil(session.receive(report(35), at: date(1001)))
        XCTAssertEqual(session.latest?.elapsed, 35)
        XCTAssertNil(session.latest?.artwork)
        XCTAssertNil(session.expireSeek(at: date(5000), uptime: 51.499))
        let backdated = date(900)
        let sample = try XCTUnwrap(session.expireSeek(at: backdated, uptime: 51.5))
        XCTAssertEqual(sample, PlaybackSample(elapsed: 35, sampledAt: backdated))
        XCTAssertFalse(session.hasPendingSeek)
        XCTAssertNil(session.failSeek(seek.id, at: date(2000)))
        XCTAssertNil(session.expireSeek(at: date(2000), uptime: 60))
    }

    func testConfirmationUsesRawElapsedAndIncludesToleranceBoundary() throws {
        var session = PlaybackSession()
        _ = session.receive(report(30), at: date(1000))
        let seek = try XCTUnwrap(session.beginSeek(to: 90, at: date(1000), uptime: 1))
        // Extrapolation puts this inside the window, but the raw report is outside it.
        XCTAssertNil(session.receive(report(88.499, playing: true), at: date(1001)))
        XCTAssertTrue(session.hasPendingSeek)
        let accepted = try XCTUnwrap(session.receive(report(88.5, playing: true), at: date(1001)))
        XCTAssertEqual(accepted.elapsed, 89.5, accuracy: 0.000001)
        XCTAssertEqual(accepted.lyrics.elapsed, accepted.elapsed)
        XCTAssertNil(accepted.correctionHold)
        XCTAssertFalse(session.hasPendingSeek)
        XCTAssertNil(session.failSeek(seek.id, at: date(1002)))
    }

    func testSameTargetAcrossResetAndReplacementRejectsOldCompletions() throws {
        var session = PlaybackSession()
        _ = session.receive(report(30), at: date(1000))
        XCTAssertTrue(session.hasSource)
        let retired = try XCTUnwrap(session.beginSeek(to: 80, at: date(1000), uptime: 1))
        session.reset()
        XCTAssertFalse(session.hasSource)
        XCTAssertNil(session.latest)
        XCTAssertFalse(session.hasPendingSeek)
        _ = session.receive(report(5), at: date(1001))
        let first = try XCTUnwrap(session.beginSeek(to: 80, at: date(1001), uptime: 2))
        let second = try XCTUnwrap(session.beginSeek(to: 80, at: date(1001), uptime: 2))
        XCTAssertNil(session.failSeek(retired.id, at: date(1001)))
        XCTAssertNil(session.failSeek(first.id, at: date(1001)))
        XCTAssertTrue(session.hasPendingSeek)
        XCTAssertEqual(session.failSeek(second.id, at: date(1001))?.elapsed, 5)
        XCTAssertNil(session.failSeek(second.id, at: date(1002)))
    }

    func testPendingSampleUsesLiveRateAndDurationForBothClocks() throws {
        var session = PlaybackSession()
        _ = session.receive(report(30), at: date(1000))
        _ = try XCTUnwrap(session.beginSeek(to: 90, at: date(1000), uptime: 2))
        XCTAssertEqual(session.sample(at: date(999), rate: 2, duration: 200)?.elapsed, 90)
        XCTAssertNil(session.sample(at: date(1000.5), rate: 0, duration: 200, ifChangedFrom: 90))
        let fast = try XCTUnwrap(session.sample(at: date(1000.5), rate: 2, duration: 200))
        XCTAssertEqual(fast, PlaybackSample(elapsed: 91, sampledAt: date(1000.5)))
        XCTAssertEqual(session.sample(at: date(1000.5), rate: 2, duration: 90.25)?.elapsed, 90.25)
    }

    func testItemChangeDuringSeekBypassesLyricHoldAndRetiresCommand() throws {
        var session = PlaybackSession()
        _ = session.receive(report(19, playing: true), at: date(1000))
        let seek = try XCTUnwrap(session.beginSeek(to: 120, at: date(1063), uptime: 2))
        let newItem = report(81, at: 1063.335, item: "two", playing: true)
        let received = try XCTUnwrap(session.receive(newItem, at: date(1063.335)))
        XCTAssertEqual(received.elapsed, 81, accuracy: 0.000001)
        XCTAssertEqual(received.lyrics.elapsed, received.elapsed)
        XCTAssertNil(received.lyrics.correctionHold)
        XCTAssertNil(session.failSeek(seek.id, at: date(1064)))
    }

    func testIndependentLyricCorrectionClearsAtExactEndOfHold() throws {
        var session = PlaybackSession()
        _ = session.receive(report(19, playing: true), at: date(1000))
        let arrival = date(1063.335)
        let newer = report(81, at: 1063.335, item: "two", playing: true)
        let sample = try XCTUnwrap(session.receive(newer, at: arrival))
        XCTAssertEqual(sample.sampledAt, arrival)
        XCTAssertNil(sample.correctionHold)
        XCTAssertEqual(sample.elapsed, 81, accuracy: 0.000001)
        XCTAssertEqual(sample.lyrics.elapsed, 82.335, accuracy: 0.000001)
        let hold = try XCTUnwrap(sample.lyrics.correctionHold)
        XCTAssertGreaterThan(hold.start, arrival)
        let settled = try XCTUnwrap(session.sample(at: hold.end, rate: 1, duration: 200))
        XCTAssertNil(settled.lyrics.correctionHold)
        XCTAssertEqual(settled.elapsed, settled.lyrics.elapsed, accuracy: 0.000001)
    }
}

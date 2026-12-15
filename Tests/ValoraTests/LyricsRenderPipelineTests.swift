import AppKit
import XCTest
import ReferenceCore
@testable import Valora

@MainActor
final class LyricsRenderPipelineTests: XCTestCase {
    private let anchor = Date(timeIntervalSince1970: 1_000_000)

    func testMetricsKeepEightEntriesInInsertionOrderAcrossTrackChanges() {
        let cache = LyricMetricsCache()
        let line = LyricLine(start: 0, text: "同一句")
        let measurements = MarqueeMeasurementCache.shared
        func lookup(_ index: Int) -> Int {
            let identity = LyricsTrackIdentity(title: "曲目", artist: "歌手",
                                               album: String(index), duration: 60)
            let before = measurements.hits + measurements.misses
            _ = cache.metrics(for: line, identity: identity)
            return measurements.hits + measurements.misses - before
        }
        for index in 0..<8 { XCTAssertEqual(lookup(index), 1) }
        XCTAssertEqual(lookup(0), 0)
        XCTAssertEqual(lookup(8), 1)
        XCTAssertEqual(lookup(1), 0)
        XCTAssertEqual(lookup(0), 1, "Reading the oldest entry must not promote it")
    }

    func testWordTextContainingFormerKeySeparatorsCannotAliasAnotherSegmentation() {
        let cache = LyricMetricsCache()
        let one = LyricLine(start: 1, text: "XY", words: [
            LyricWord(text: "X\u{1e}2.0\u{1f}1.0\u{1f}Y", start: 1, duration: 1)
        ])
        let two = LyricLine(start: 1, text: "XY", words: [
            LyricWord(text: "X", start: 1, duration: 1),
            LyricWord(text: "Y", start: 2, duration: 1)
        ])
        XCTAssertEqual(cache.metrics(for: one).wordWidths.count, 1)
        XCTAssertEqual(cache.metrics(for: two).wordWidths.count, 2)
        XCTAssertEqual(cache.metrics(for: one).wordWidths.count, 1)
    }

    func testWordSearchMatchesPrefixScanForTiesSeeksAndMalformedTiming() {
        let starts: [[Double]] = [
            [], [1], [1, 1, 1, 2], [1, 3, 2, 4], [3, 1, 1, 1],
            [1, .nan, 2, 3], [-.infinity, 1, 1, 2], [1, .infinity, 1, 2]
        ]
        let samples: [Double] = [0, 1, 1.5, 3, 2.5, 2, 1.125, 8, .nan, .infinity, -.infinity]
        let reference = LyricTimeline(lines: [])
        for times in starts {
            let words = times.enumerated().map { index, start in
                LyricWord(text: "字", start: start, duration: [1.0, 0, -1, 0.5][index])
            }
            let line = LyricLine(start: 0.5, text: "甲乙丙丁", words: words)
            let metrics = LyricsLineMetrics(line: line)
            for time in samples {
                let expected = reference.wordProgress(in: line, at: time)
                let actual = metrics.currentWord(at: time)
                XCTAssertEqual(actual?.index, expected?.index, "\(times) at \(time)")
                XCTAssertEqual(actual?.fraction, expected?.fraction, "\(times) at \(time)")
            }
        }
    }

    func testThirtyFramesPreserveFillAndOffset() throws {
        let words = (0..<128).map {
            LyricWord(text: "字", start: Double($0) / 32, duration: 1.0 / 32)
        }
        let line = LyricLine(start: 0, text: String(repeating: "字", count: words.count), words: words)
        let timeline = LyricTimeline(lines: [line, LyricLine(start: 4, text: "下一句")])
        let metrics = LyricsLineMetrics(line: line)
        let input = NativeLyricsRowSnapshot(identity: nil, timeline: timeline, elapsed: 2,
            sampledAt: anchor, rate: 1, playing: true, duration: 60, width: 90, textBackend: .coreText)
        let view = NativeLyricsRowView(frame: NSRect(x: 0, y: 0, width: input.width, height: 17))
        defer { view.stop() }
        view.debugNow = { self.anchor }
        view.apply(input)
        for frame in 0...30 {
            let date = anchor.addingTimeInterval(Double(frame) / 30)
            if frame > 0 { view.render(at: date) }
            let elapsed = input.playbackClock.elapsed(at: date)
            let word = try XCTUnwrap(timeline.wordProgress(in: line, at: elapsed))
            let prefix = metrics.prefixes[word.index]
            let width = metrics.wordWidths[word.index]
            XCTAssertEqual(view.debugLine, line)
            XCTAssertEqual(view.debugLineEnd, 4)
            XCTAssertEqual(view.debugFill, LyricsLineLayout.fillWidth(
                prefixWidth: prefix, currentWordWidth: width, fraction: word.fraction,
                totalWidth: metrics.totalWidth))
            XCTAssertEqual(view.debugOffset, LyricsLineLayout.followingOffset(
                prefixWidth: prefix, currentWordWidth: width, fraction: word.fraction,
                totalWidth: metrics.totalWidth, availableWidth: input.width))
        }
        XCTAssertEqual(view.frameTicks, 31)
        XCTAssertEqual(view.maskUpdates, 31)
        XCTAssertEqual(view.switchCount, 1)
        XCTAssertEqual(view.captureWindowCreations, 0)
        XCTAssertNil(view.window)
    }

    func testBoundaryRefreshFollowsReplacementSeekPauseAndFinalLine() {
        let first = LyricLine(start: 2, text: "甲")
        let last = LyricLine(start: 6, text: "乙")
        var input = NativeLyricsRowSnapshot(identity: nil,
            timeline: LyricTimeline(lines: [first, LyricLine(start: 9, text: "旧"), last]),
            elapsed: 0, sampledAt: anchor, rate: 1, playing: true, duration: 60,
            width: 200, textBackend: .coreText, switchAnimation: false)
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        view.debugNow = { self.anchor }
        view.setActive(true)
        view.apply(input)
        XCTAssertNil(view.debugLine)
        XCTAssertTrue(view.debugHasBoundaryWake)
        input.elapsed = 2
        view.apply(input)
        XCTAssertEqual(view.debugLineEnd, 6)
        input.timeline = LyricTimeline(lines: [first, LyricLine(start: 4, text: "新"), last])
        view.apply(input)
        XCTAssertEqual(view.debugLineEnd, 4)
        XCTAssertTrue(view.debugHasBoundaryWake)
        view.render(at: anchor.addingTimeInterval(2))
        XCTAssertEqual(view.debugLine?.text, "新")
        XCTAssertEqual(view.debugLineEnd, 6)
        view.render(at: anchor.addingTimeInterval(4))
        XCTAssertEqual(view.debugLine, last)
        XCTAssertEqual(view.debugLineEnd, 60)
        XCTAssertFalse(view.debugHasBoundaryWake)
        input.elapsed = 6
        input.duration = 90
        input.playing = false
        view.apply(input)
        XCTAssertEqual(view.debugLineEnd, 90)
        input.elapsed = 2
        view.apply(input)
        view.render(at: anchor.addingTimeInterval(20))
        XCTAssertEqual(view.debugLine, first)
        XCTAssertEqual(view.debugLineEnd, 4)
        XCTAssertFalse(view.debugHasBoundaryWake)
        XCTAssertFalse(view.debugIsClockRunning)
        XCTAssertEqual(view.captureWindowCreations, 0)
    }
}

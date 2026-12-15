#if DEBUG
import AppKit
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class LyricsPerformanceTests: XCTestCase {
    private let anchor = Date(timeIntervalSinceReferenceDate: 0)

    private func snapshot(_ timeline: LyricTimeline, elapsed: Double = 0) -> NativeLyricsRowSnapshot {
        NativeLyricsRowSnapshot(identity: nil, timeline: timeline, elapsed: elapsed, sampledAt: anchor,
                                rate: 1, playing: true, duration: 60, width: 80,
                                textBackend: .coreText, switchAnimation: false)
    }

    func testSingleRowKeepsEveryTickAndMaskSampleWithoutRepeatedSelection() {
        let clock = NativeLyricsRowClock.shared
        let line = LyricLine(start: 0, text: "连续高亮", words: [
            LyricWord(text: "连续高亮", start: 0, duration: 2)
        ])
        let input = snapshot(LyricTimeline(lines: [line, LyricLine(start: 3, text: "下一行")]))
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        var now = anchor
        view.debugNow = { now }
        let batches = clock.debugDispatchSnapshots
        view.setActive(true)
        view.apply(input)
        let initialMasks = view.maskUpdates
        for frame in 1...30 {
            now = anchor.addingTimeInterval(Double(frame) / 30)
            clock.debugFire()
        }
        XCTAssertEqual(view.clockTickCount, 30)
        XCTAssertEqual(view.frameTicks, 31)
        XCTAssertEqual(view.maskUpdates - initialMasks, 30)
        XCTAssertEqual(view.debugLineLookups, 1)
        XCTAssertEqual(clock.debugDispatchSnapshots, batches)
        XCTAssertNil(view.window)

        let other = NativeLyricsRowView(frame: .zero)
        defer { other.stop() }
        other.debugNow = { now }
        other.setActive(true)
        other.apply(input)
        clock.debugFire()
        XCTAssertEqual(clock.debugDispatchSnapshots, batches + 1)
        XCTAssertEqual(view.clockTickCount, 31)
        XCTAssertEqual(other.clockTickCount, 1)
    }

    func testSeeksRespectTiesEmptyMarkersAndTheFinalLineBeyondItsScrollDeadline() {
        let timeline = LyricTimeline(lines: [
            LyricLine(start: 1, text: "同一时间"),
            LyricLine(start: 1, text: "实际显示"),
            LyricLine(start: 3, text: ""),
            LyricLine(start: 5, text: "末行")
        ])
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        view.debugNow = { self.anchor }
        view.apply(snapshot(timeline))
        for time in [0.5, 1, 2.75, 1, 3, 4, 5, 100, 4, 1, 0, 5, 3, 1] {
            view.render(at: anchor.addingTimeInterval(time))
            XCTAssertEqual(view.debugLine, timeline.line(at: time), "sample \(time)")
        }
        XCTAssertEqual(view.debugLineLookups, 11)
    }

    func testSameRevisionReplacementChangesWordsAndSuccessorAndStopDropsSelection() {
        let old = LyricLine(start: 0, text: "甲")
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        view.debugNow = { self.anchor }
        var input = snapshot(LyricTimeline(lines: [old, LyricLine(start: 6, text: "乙")]), elapsed: 1)
        view.apply(input)
        let replacement = LyricLine(start: 0, text: "甲", words: [
            LyricWord(text: "甲", start: 0, duration: 2)
        ])
        input.timeline = LyricTimeline(lines: [replacement, LyricLine(start: 4, text: "乙")])
        view.apply(input)
        XCTAssertEqual(view.debugLine, replacement)
        XCTAssertGreaterThan(view.debugFill, 0)
        input.timeline = LyricTimeline(lines: [replacement, LyricLine(start: 2, text: "丙")])
        view.apply(input)
        XCTAssertEqual(view.debugLineEnd, 2)
        view.render(at: anchor.addingTimeInterval(1))
        XCTAssertEqual(view.debugLine?.text, "丙")
        view.stop()
        XCTAssertNil(view.debugLine)
        view.apply(snapshot(LyricTimeline(lines: [old])))
        XCTAssertEqual(view.debugLine, old)
    }

    func testUnsortedLegacyTimelineKeepsPrefixSearchAfterBackwardSeek() throws {
        let data = Data(#"{"lines":[{"start":0,"text":"A","words":[]},{"start":9,"text":"B","words":[]},{"start":3,"text":"C","words":[]},{"start":20,"text":"D","words":[]}]}"#.utf8)
        let timeline = try JSONDecoder().decode(LyricTimeline.self, from: data)
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        view.debugNow = { self.anchor }
        view.apply(snapshot(timeline))
        for time in [10.0, 4, 8, 9, 3, 10] {
            view.render(at: anchor.addingTimeInterval(time))
            XCTAssertEqual(view.debugLine, timeline.line(at: time), "sample \(time)")
        }
        XCTAssertEqual(view.debugLineLookups, 7)
    }
}
#endif

import AppKit
import XCTest
@testable import Valora

@MainActor
final class PlayerRenderingTests: XCTestCase {
    func testMarqueeReusesRowMeasurementAcrossNativeLayoutAndOverflowChanges() {
        let view = MarqueeLabelView(frame: NSRect(x: 0, y: 0, width: 64, height: 24))
        let cache = MarqueeMeasurementCache.shared
        cache.resetForTesting()
        defer { cache.resetForTesting() }
        let row = MarqueeLabel.Row("漫长的一首歌 · A long title", size: 13.5, weight: .semibold)
        let expected = NSSize(width: row.measured.width + 4.5, height: row.measured.height)
        view.configure(text: row.text, size: row.size, weight: row.weight, color: .white,
                       longestWidth: row.measured.width, reduceMotion: false, measured: row.measured)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.intrinsicContentSize, expected)
        for width in [expected.width + 1, expected.width - 1] {
            view.setFrameSize(NSSize(width: width, height: 24))
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.intrinsicContentSize, expected)
        }
        view.configure(text: row.text, size: row.size, weight: row.weight, color: .gray,
                       longestWidth: row.measured.width + 20, reduceMotion: true, active: false)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.intrinsicContentSize, expected)
        XCTAssertNil(view.window)
        XCTAssertEqual(cache.misses, 1)
        XCTAssertEqual(cache.hits, 0, "Layout and glyph rebuilds must not revisit the shared cache")
    }

    func testStandaloneMarqueeInvalidatesForTextSizeAndWeight() {
        let view = MarqueeLabelView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        let cache = MarqueeMeasurementCache.shared
        cache.resetForTesting()
        defer { cache.resetForTesting() }
        func check(_ text: String, size: CGFloat, weight: NSFont.Weight) {
            view.configure(text: text, size: size, weight: weight, color: .white,
                           longestWidth: 200, reduceMotion: false)
            let measured = (text as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight), .kern: 0.05
            ])
            XCTAssertEqual(view.intrinsicContentSize, NSSize(width: measured.width + 4.5, height: measured.height))
        }
        check("歌名", size: 13.5, weight: .semibold)
        check("艺术家", size: 13.5, weight: .semibold)
        check("艺术家", size: 13, weight: .semibold)
        check("艺术家", size: 13, weight: .medium)
        check("艺术家", size: 13, weight: .medium)
        XCTAssertEqual(cache.misses, 4)
        XCTAssertEqual(cache.hits, 0)
    }

    func testProgressFormatsEachVisibleAndAccessibleTimeOnce() {
        var calls = [Double]()
        func format(_ value: Double) -> String {
            calls.append(value)
            return String(value)
        }
        let total = MediaProgressLabels(elapsed: 4.25, duration: 90, showRemaining: false, format: format)
        XCTAssertEqual(calls, [4.25, 90])
        XCTAssertEqual(total.trailing, "90.0")
        XCTAssertEqual(total.accessibilityValue, "4.25 / 90.0")
        calls.removeAll()
        let remaining = MediaProgressLabels(elapsed: 4.25, duration: 90, showRemaining: true, format: format)
        XCTAssertEqual(calls, [4.25, 90, 85.75])
        XCTAssertEqual(remaining.trailing, "-85.75")
        XCTAssertEqual(remaining.accessibilityValue, total.accessibilityValue)
        calls.removeAll()
        for duration in [0, -1, Double.infinity, Double.nan] {
            let invalid = MediaProgressLabels(elapsed: 4.25, duration: duration, showRemaining: true, format: format)
            XCTAssertEqual(invalid.elapsed, "-:--")
            XCTAssertEqual(invalid.trailing, "-:--")
            XCTAssertEqual(invalid.accessibilityValue, "不可用")
        }
        XCTAssertTrue(calls.isEmpty)
    }

    func testProgressMatchesPreviousRoundingPaddingAndInvalidValues() {
        func original(_ value: Double) -> String {
            guard value.isFinite, value >= 0, value < Double(Int.max) else { return "-:--" }
            let seconds = Int(value)
            return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
        }
        let duration = 7_209.99
        for elapsed in [0.0, 9.999, 10, 59.999, 60, 65, 3_600, duration, duration + 1,
                        -1, Double(Int.max), Double.infinity, Double.nan] {
            let remaining = MediaProgressLabels(elapsed: elapsed, duration: duration, showRemaining: true)
            XCTAssertEqual(remaining.elapsed, original(elapsed))
            XCTAssertEqual(remaining.trailing, "-" + original(duration - elapsed))
            XCTAssertEqual(remaining.accessibilityValue, "\(original(elapsed)) / \(original(duration))")
            let total = MediaProgressLabels(elapsed: elapsed, duration: duration, showRemaining: false)
            XCTAssertEqual(total.trailing, original(duration))
            XCTAssertEqual(total.accessibilityValue, remaining.accessibilityValue)
        }
    }
}

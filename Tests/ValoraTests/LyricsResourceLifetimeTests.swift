import AppKit
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class LyricsResourceLifetimeTests: XCTestCase {
    private let anchor = Date(timeIntervalSince1970: 1_000_000)
    private let first = LyricLine(start: 0, text: "甲",
                                  words: [LyricWord(text: "甲", start: 0, duration: 2)])
    private let second = LyricLine(start: 2, text: "乙")

    private func input(_ backend: NativeLyricsTextBackend) -> NativeLyricsRowSnapshot {
        NativeLyricsRowSnapshot(identity: nil, timeline: LyricTimeline(lines: [first, second]),
            elapsed: 0.5, sampledAt: anchor, rate: 1, playing: true, duration: 60,
            width: 120, textBackend: backend, switchAnimation: false)
    }

    private func pixels() throws -> NativeLyricsStaticLine {
        let context = try XCTUnwrap(CGContext(data: nil, width: 24, height: 34,
            bitsPerComponent: 8, bytesPerRow: 96, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let rect = CGRect(x: 0, y: 0, width: 24, height: 34)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(rect)
        let base = try XCTUnwrap(context.makeImage())
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        return NativeLyricsStaticLine(lineKey: "one", base: base, accent: try XCTUnwrap(context.makeImage()),
            pointSize: CGSize(width: 12, height: 17), maskWidth: 3, viewportWidth: 120,
            positionX: 54, positionY: 0, imageScale: 2)
    }

    func testFinalStopDetachesInputAndTextEvenIfAppKitLaysOutAgain() throws {
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        view.debugNow = { self.anchor }
        view.setActive(true)
        let snapshot = input(.coreText)
        view.apply(snapshot)
        let container = try XCTUnwrap(view.layer?.sublayers?.first?.sublayers?.first)
        let textLayers = try XCTUnwrap(container.sublayers).compactMap { $0 as? CATextLayer }
        XCTAssertEqual(textLayers.count, 2)
        XCTAssertTrue(textLayers.allSatisfy { $0.string != nil })
        let frames = view.frameTicks
        let builds = view.textBuilds
        view.stop()
        view.stop()
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.debugSetBackingScale(3)
        view.render(at: anchor.addingTimeInterval(3))
        XCTAssertEqual(view.frameTicks, frames)
        XCTAssertEqual(view.textBuilds, builds)
        XCTAssertNil(view.debugLine)
        XCTAssertTrue(view.debugLineKey.isEmpty)
        XCTAssertNil(view.debugAccentColor)
        XCTAssertTrue(textLayers.allSatisfy { $0.string == nil })
        XCTAssertFalse(view.debugIsClockRunning)
        XCTAssertFalse(view.debugHasBoundaryWake)
        XCTAssertNil(view.window)

        var lines: [LyricLine?] = []
        view.onLineChange = { lines.append($0) }
        view.onLineChangeWillApply = { _, _ in XCTFail("Rebinding is a first frame"); return false }
        view.setActive(true)
        view.apply(snapshot)
        XCTAssertEqual(lines, [first])
        XCTAssertEqual(view.textBuilds, builds + 1)
        XCTAssertTrue(view.debugIsClockRunning)
    }

    #if DEBUG
    func testRetirementKeepsFrozenImagesUntilFinalStopAndAllowsRebinding() throws {
        let line = try pixels()
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        view.debugNow = { self.anchor }
        let snapshot = input(.swiftUI)
        var preparations = 0
        let preparer = NativeLyricsTextPreparer()
        preparer.debugPrepareImages = {
            preparations += 1
            return (line.base, line.accent, line.pointSize)
        }
        view.textPreparer = preparer
        view.apply(snapshot)
        XCTAssertTrue(view.debugHasTimeline)
        let before = try XCTUnwrap(view.frozenTransitionLine())
        XCTAssertGreaterThan(before.maskWidth, 0)
        #if VALORA_LYRICS_EXPERIMENT
        view.lastAppliedInput = NativeLyricsAppliedKey(snapshot: snapshot, active: false,
            hostIdentity: "song", hostGeneration: 1, failRender: false)
        #endif
        view.retireForTransition()
        view.debugSetBackingScale(3)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.render(at: anchor.addingTimeInterval(3))
        view.apply(snapshot)
        let frozen = try XCTUnwrap(view.frozenTransitionLine())
        XCTAssertTrue(frozen.base === before.base)
        XCTAssertTrue(frozen.accent === before.accent)
        XCTAssertEqual(frozen.maskWidth, before.maskWidth)
        XCTAssertEqual(frozen.positionX, before.positionX)
        XCTAssertEqual(frozen.imageScale, before.imageScale)
        XCTAssertEqual(preparations, 1)
        XCTAssertFalse(view.debugHasTimeline)
        XCTAssertTrue(view.debugUsesImageContents)
        view.stop()
        XCTAssertNil(view.frozenTransitionLine())
        XCTAssertNil(view.textPreparer)
        XCTAssertFalse(view.debugUsesImageContents)
        XCTAssertEqual(view.debugImageByteEstimate, 0)
        #if VALORA_LYRICS_EXPERIMENT
        XCTAssertNil(view.lastAppliedInput)
        #endif
        var incoming: LyricLine?
        view.textPreparer = preparer
        view.onLineChange = { incoming = $0 }
        view.apply(snapshot)
        XCTAssertEqual(incoming, first)
        XCTAssertEqual(preparations, 2)
        XCTAssertTrue(view.debugUsesImageContents)
        XCTAssertEqual(preparer.windowCreations, 0)
        XCTAssertEqual(view.captureWindowCreations, 0)
    }
    #endif

    #if VALORA_LYRICS_EXPERIMENT
    func testLegacyViewportClearsLayerImagesAndAcceptsTheSameLineAgain() throws {
        let line = try pixels()
        let view = StaticLyricsLineNSView(staticLine: line)
        let layers = try XCTUnwrap(view.layer?.sublayers?.first?.sublayers)
        XCTAssertEqual(layers.count, 2)
        XCTAssertTrue(layers.allSatisfy { $0.contents != nil })
        view.clear()
        XCTAssertTrue(layers.allSatisfy { $0.contents == nil })
        view.apply(line)
        XCTAssertTrue(layers.allSatisfy { $0.contents != nil })
        XCTAssertNil(view.window)
    }

    #if DEBUG
    func testOwnerReleasedDuringLegacyTransitionInvalidatesItsRepeatingTimer() throws {
        let line = try pixels()
        weak var released: LyricsRowExperimentHost?
        let timer: Timer
        do {
            let owner = LyricsRowExperimentHost()
            released = owner
            owner.begin(identity: "lock")
            owner.reportLine(first, outgoing: nil, generation: owner.generation, identity: "lock")
            owner.reportLine(second, outgoing: line, generation: owner.generation, identity: "lock")
            timer = try XCTUnwrap(owner.debugTransitionTimer)
            XCTAssertTrue(timer.isValid)
            XCTAssertEqual(owner.textPreparer.windowCreations, 0)
        }
        XCTAssertNil(released)
        XCTAssertFalse(timer.isValid)
    }

    func testKeyedHandoffReleasesTimelineWithoutDroppingTheOutgoingPixels() async throws {
        let owner = LyricsRowExperimentHost()
        owner.transitionStrategy = .build26SwiftUI
        owner.begin(identity: "desktop")
        let line = try pixels()
        owner.textPreparer.debugPrepareImages = { (line.base, line.accent, line.pointSize) }
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop(); owner.invalidate() }
        view.debugNow = { self.anchor }
        view.textPreparer = owner.textPreparer
        owner.registerNativeView(view)
        view.onLineChangeWillApply = { [weak view] nextLine, outgoing in
            guard let view else { return false }
            return owner.handoffToNextLine(from: view, nextLine: nextLine, outgoing: outgoing)
        }
        view.apply(input(.swiftUI))
        let presentation = owner.presentationID
        view.render(at: anchor.addingTimeInterval(2))
        XCTAssertTrue(view.diagnosticRetired)
        XCTAssertFalse(view.debugHasTimeline)
        XCTAssertTrue(view.debugUsesImageContents)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { DispatchQueue.main.async { done.resume() } }
        }
        XCTAssertEqual(owner.presentationID, presentation + 1)
        XCTAssertEqual(owner.displayedLine, second)
        XCTAssertNil(owner.outgoing)
        XCTAssertTrue(view.debugUsesImageContents)
        view.stop()
        XCTAssertNil(view.frozenTransitionLine())
        XCTAssertTrue(owner.textPreparer.isAvailable)
        XCTAssertEqual(owner.textPreparer.windowCreations, 0)
        XCTAssertEqual(view.captureWindowCreations, 0)
    }
    #endif
    #endif
}

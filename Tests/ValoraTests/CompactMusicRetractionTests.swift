import XCTest
import ReferenceCore
@testable import Valora

@MainActor
final class CompactMusicRetractionTests: XCTestCase {
    private final class Animator: NotchRetractionAnimating {
        var pending: [@MainActor () -> Void] = []
        var willCommit: (@MainActor () -> Void)?
        var didCommit: (@MainActor () -> Void)?

        func animate(_ changes: @escaping @MainActor () -> Void,
                     completion: @escaping @MainActor () -> Void) {
            willCommit?()
            changes()
            pending.append(completion)
            didCommit?()
        }

        func finishNext(file: StaticString = #filePath, line: UInt = #line) {
            guard !pending.isEmpty else {
                XCTFail("Expected a pending compact retraction", file: file, line: line)
                return
            }
            pending.removeFirst()()
        }
    }

    private var model: AppModel!
    private var source: PushSystem!
    private var controller: MediaController!
    private var animator: Animator!

    private func startFixture() {
        let suite = "valora.tests.compact-retraction.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "forceSimulatedNotch")
        defaults.set(["enableCodexUsage": true], forKey: "referenceSettingsUI")
        model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                         auxiliaryRightWidth: nil, menuBarHeight: 30, simulated: true)
        animator = Animator()
        model.presenter = PresentationController(model, retractionAnimator: animator)
        source = PushSystem()
        controller = MediaController(model, system: source, tickScheduler: ManualMediaScheduler())
        controller.start()
        addTeardownBlock { @MainActor [controller = self.controller!] in
            controller.stop()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
    }

    private func pushTrack(playing: Bool) {
        let snapshot = SystemMediaSnapshot([
            "bundleIdentifier": "com.test.player", "contentItemIdentifier": "stationary-track",
            "title": "Sample track", "artist": "Artist", "durationMicros": 180_000_000,
            "elapsedTimeMicros": 12_000_000, "playing": playing, "playbackRate": playing ? 1.0 : 0.0
        ])!
        source.push(snapshot)
    }

    func testEmptySessionIsImmediatelyEligibleWithoutAnAnimation() {
        startFixture()
        let defaultSize = model.visibleSize
        XCTAssertTrue(model.eligibleForIdleStatus)
        source.push(nil)
        XCTAssertTrue(animator.pending.isEmpty)
        XCTAssertEqual(model.visibleSize, defaultSize)
        XCTAssertTrue(model.eligibleForIdleStatus)
    }

    func testPauseGraceExpiresBeforeRetractionAndReadoutsWaitForItsCompletion() async {
        startFixture()
        let defaultSize = model.visibleSize
        pushTrack(playing: true)
        let musicSize = model.visibleSize
        XCTAssertGreaterThan(musicSize.width, defaultSize.width)
        let started = XCTestExpectation(description: "Paused music started retracting")
        animator.didCommit = { started.fulfill() }
        pushTrack(playing: false)
        XCTAssertEqual(model.visibleSize, musicSize)
        XCTAssertFalse(model.eligibleForIdleStatus)
        XCTAssertTrue(animator.pending.isEmpty)

        let result = await XCTWaiter.fulfillment(of: [started], timeout: 6)
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(model.title, "Sample track")
        XCTAssertEqual(model.visibleSize, defaultSize)
        XCTAssertFalse(model.eligibleForIdleStatus)
        model.presenter.pointerEntered(true)
        XCTAssertFalse(model.eligibleForIdleStatus)
        animator.finishNext()
        XCTAssertTrue(model.eligibleForIdleStatus, "Pointer movement must not invalidate the only live completion")
    }

    func testMissingSnapshotRetractsOnceAndRepeatedNilKeepsTheCompletion() {
        startFixture()
        let defaultSize = model.visibleSize
        pushTrack(playing: true)
        let musicSize = model.visibleSize
        XCTAssertGreaterThan(musicSize.width, defaultSize.width)
        animator.willCommit = { [model] in
            XCTAssertEqual(model?.visibleSize, musicSize, "Session loss must not shrink the wings ahead of the transaction")
        }
        source.push(nil)
        source.push(nil)
        XCTAssertFalse(model.hasTrack)
        XCTAssertEqual(model.visibleSize, defaultSize)
        XCTAssertEqual(animator.pending.count, 1)
        XCTAssertFalse(model.eligibleForIdleStatus)
        animator.finishNext()
        XCTAssertTrue(model.eligibleForIdleStatus)
    }

    func testMediaSourceErrorHonorsTheSameReadoutBoundary() {
        startFixture()
        let defaultSize = model.visibleSize
        pushTrack(playing: true)
        source.fail("stream ended")
        XCTAssertFalse(model.hasTrack)
        XCTAssertEqual(model.visibleSize, defaultSize)
        XCTAssertEqual(animator.pending.count, 1)
        XCTAssertFalse(model.eligibleForIdleStatus)
        animator.finishNext()
        XCTAssertTrue(model.eligibleForIdleStatus)
    }

    func testExpandedPlayerLosingItsTrackDoesNotRunACompactRetraction() {
        startFixture()
        pushTrack(playing: true)
        model.presenter.expand()
        XCTAssertTrue(model.expanded)
        source.push(nil)
        XCTAssertTrue(animator.pending.isEmpty)
        XCTAssertFalse(model.hasTrack)
        XCTAssertTrue(model.expanded)
        XCTAssertFalse(model.eligibleForIdleStatus)
        model.presenter.resetForScreenChange()
    }

    func testChangingScreenInvalidatesAFormerWingsCompletion() {
        startFixture()
        pushTrack(playing: true)
        source.push(nil)
        model.presenter.resetForScreenChange()
        XCTAssertTrue(model.eligibleForIdleStatus)
        pushTrack(playing: true)
        source.push(nil)
        animator.finishNext()
        XCTAssertFalse(model.eligibleForIdleStatus)
        animator.finishNext()
        XCTAssertTrue(model.eligibleForIdleStatus)
    }

    func testInterruptedRetractionCannotRevealReadoutsDuringTheNextRetraction() {
        startFixture()
        let defaultSize = model.visibleSize
        pushTrack(playing: true)
        source.push(nil)
        pushTrack(playing: true)
        XCTAssertGreaterThan(model.visibleSize.width, defaultSize.width)
        XCTAssertFalse(model.eligibleForIdleStatus)
        source.push(nil)
        XCTAssertEqual(model.visibleSize, defaultSize)
        XCTAssertEqual(animator.pending.count, 2)
        animator.finishNext()
        XCTAssertFalse(model.eligibleForIdleStatus, "The first completion belongs to the interrupted retraction")
        animator.finishNext()
        XCTAssertTrue(model.eligibleForIdleStatus)
    }
}

import Combine
import Foundation
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class IdleMediaClockTests: XCTestCase {
    private final class Source: SystemMediaProviding {
        var onSnapshot: (@MainActor (SystemMediaSnapshot?) -> Void)?
        var onError: (@MainActor (String) -> Void)?
        var completion: (@MainActor (Bool) -> Void)?
        var starts = 0
        var stops = 0
        func start() { starts += 1 }
        func stop() { stops += 1 }
        func perform(_ arguments: [String], expected: SystemMediaSnapshot, requireSameTrack: Bool,
                     completion: @escaping @MainActor (Bool) -> Void) {
            self.completion = completion
        }
        func send(playing: Bool, elapsed: Int = 12) {
            onSnapshot?(SystemMediaSnapshot([
                "bundleIdentifier": "valora.fixture", "title": "Song", "durationMicros": 180_000_000,
                "elapsedTimeMicros": elapsed * 1_000_000, "playing": playing
            ]))
        }
    }

    private func withController(
        _ run: (AppModel, MediaController, Source, ManualMediaScheduler) throws -> Void
    ) throws {
        let suite = "valora.idle-clock." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "enableNowPlaying")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        let source = Source()
        let scheduler = ManualMediaScheduler()
        let controller = MediaController(model, system: source, retryInterval: 0, tickScheduler: scheduler)
        controller.start()
        defer { withExtendedLifetime(model) { controller.stop() } }
        try run(model, controller, source, scheduler)
    }

    func testSilentStreamPauseAndEmptyReportsHaveNoTimerButAcceptImmediateChanges() throws {
        try withController { model, _, source, clock in
            XCTAssertTrue(clock.tokens.isEmpty)
            source.onSnapshot?(nil)
            source.send(playing: false)
            source.send(playing: false, elapsed: 13)
            XCTAssertEqual(model.elapsed, 13)
            model.lockScreen.musicCardVisible = true
            XCTAssertTrue(clock.tokens.isEmpty)
            source.send(playing: true, elapsed: 17)
            XCTAssertTrue(model.playing)
            XCTAssertEqual(model.elapsed, 17)
            source.send(playing: true, elapsed: 18)
            XCTAssertEqual(clock.tokens.count, 1)
            XCTAssertEqual(clock.liveCount, 1)
            source.send(playing: false, elapsed: 19)
            XCTAssertEqual(clock.liveCount, 0)
            source.send(playing: true, elapsed: 20)
            XCTAssertEqual(clock.liveCount, 1)
            source.onSnapshot?(nil)
            XCTAssertEqual(clock.liveCount, 0)
            XCTAssertEqual(source.starts, 1)
            XCTAssertEqual(source.stops, 0)
            XCTAssertEqual(model.title, "暂无播放")
        }
    }

    func testUnconfirmedPlayPauseAndFailedFeedbackDoNotStrandTheClock() throws {
        try withController { model, controller, source, clock in
            source.send(playing: false)
            controller.command(.playPause)
            XCTAssertTrue(model.playing)
            XCTAssertEqual(clock.liveCount, 1)
            source.completion?(false)
            XCTAssertFalse(model.playing)
            XCTAssertEqual(clock.liveCount, 0)
            source.send(playing: true)
            controller.command(.playPause)
            XCTAssertFalse(model.playing)
            XCTAssertEqual(clock.liveCount, 1, "the source can still be advancing")
            source.send(playing: false, elapsed: 13)
            XCTAssertEqual(clock.liveCount, 0)
            source.completion?(false)
            XCTAssertFalse(model.playing)
            XCTAssertEqual(clock.liveCount, 0)
        }
    }

    func testPausedSeekKeepsDeadlineUntilFailureOrConfirmation() throws {
        try withController { model, controller, source, clock in
            source.send(playing: false)
            controller.seek(44)
            XCTAssertEqual(clock.liveCount, 1)
            source.send(playing: false, elapsed: 14)
            XCTAssertEqual(model.elapsed, 44)
            XCTAssertEqual(clock.liveCount, 1)
            source.completion?(false)
            XCTAssertEqual(model.elapsed, 14)
            XCTAssertEqual(clock.liveCount, 0)
            controller.seek(53)
            source.send(playing: false, elapsed: 53)
            XCTAssertEqual(clock.liveCount, 0)
            source.completion?(false)
            XCTAssertEqual(model.elapsed, 53)
        }
    }

    func testSilentReconnectAndSubsequentFailureRestartOnlyRecoveryWork() throws {
        try withController { model, _, source, clock in
            XCTAssertEqual(clock.liveCount, 0)
            source.onError?("test")
            XCTAssertEqual(clock.liveCount, 1)
            for _ in 0..<3 { clock.fire() }
            XCTAssertEqual(source.starts, 1)
            clock.fire()
            XCTAssertEqual(source.starts, 2)
            XCTAssertEqual(clock.liveCount, 0)
            source.send(playing: false)
            XCTAssertNil(model.playbackSource.error)
            source.onError?("second")
            XCTAssertEqual(clock.liveCount, 1)
            for _ in 0..<4 { clock.fire() }
            XCTAssertEqual(source.starts, 3)
            XCTAssertEqual(clock.liveCount, 0)
            source.send(playing: true)
            XCTAssertEqual(clock.liveCount, 1)
        }
    }

    func testWakeFallbackRetiresOnStablePauseAndStaleTickDoesNotAdvanceNewPhase() throws {
        try withController { model, controller, source, clock in
            source.send(playing: false)
            controller.setAllDisplaysAsleep(true)
            var checks = 0
            controller.refreshDisplayPower = { [weak controller] in
                checks += 1
                controller?.setAllDisplaysAsleep(false)
            }
            let prior = try XCTUnwrap(clock.tokens.first)
            XCTAssertEqual(clock.liveCount, 1)
            clock.fire()
            XCTAssertEqual(checks, 1)
            XCTAssertEqual(clock.liveCount, 0)
            source.send(playing: true)
            var snapshots = 0
            let subscription = model.progress.$snapshot.dropFirst().sink { _ in snapshots += 1 }
            defer { subscription.cancel() }
            prior.action()
            XCTAssertEqual(checks, 1)
            clock.fire()
            XCTAssertEqual(checks, 2)
            XCTAssertEqual(snapshots, 1)
            for _ in 0..<3 { clock.fire() }
            XCTAssertEqual(snapshots, 1)
            model.lockScreen.musicCardVisible = true
            XCTAssertEqual(snapshots, 2)
            for _ in 0..<4 { clock.fire() }
            XCTAssertEqual(snapshots, 6)
        }
    }
}

import Foundation
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class RetiredCallbackTests: XCTestCase {
    private func report(_ title: String) -> SystemMediaSnapshot {
        SystemMediaSnapshot([
            "bundleIdentifier": "test.player", "title": title, "playing": true,
            "durationMicros": 200_000_000, "elapsedTimeMicros": 35_000_000
        ])!
    }

    private func withMedia(_ exercise: (AppModel, MediaController, PushSystem, ManualMediaScheduler) throws -> Void) throws {
        let suite = "valora.retired-media." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "enableNowPlaying")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        let source = PushSystem()
        let scheduler = ManualMediaScheduler()
        let controller = MediaController(model, system: source, retryInterval: 0, tickScheduler: scheduler)
        source.initial = report("First")
        controller.start()
        defer { withExtendedLifetime(model) { controller.stop() } }
        try exercise(model, controller, source, scheduler)
    }

    func testRestartRejectsCallbacksCapturedBeforeStop() throws {
        try withMedia { model, controller, source, _ in
            let reportFromFirst = try XCTUnwrap(source.onSnapshot)
            let failureFromFirst = try XCTUnwrap(source.onError)
            controller.stop()
            source.initial = report("Second")
            controller.start()
            let sample = model.progress.snapshot
            reportFromFirst(report("Retired"))
            XCTAssertEqual(model.title, "Second")
            failureFromFirst("retired failure")
            XCTAssertEqual(model.progress.snapshot, sample)
            XCTAssertNil(model.playbackSource.error)
            source.push(report("Third"))
            XCTAssertEqual(model.title, "Third")
        }
    }

    func testReconnectRejectsCallbacksFromFailedStreamAndKeepsCurrentTick() throws {
        try withMedia { model, _, source, scheduler in
            let reportFromFirst = try XCTUnwrap(source.onSnapshot)
            let failureFromFirst = try XCTUnwrap(source.onError)
            source.fail("stream ended")
            source.initial = report("Recovered")
            for _ in 0..<4 { scheduler.fire() }
            XCTAssertEqual(source.starts, 2)
            XCTAssertEqual(scheduler.tokens.count, 1)
            XCTAssertEqual(model.title, "Recovered")
            reportFromFirst(nil)
            XCTAssertEqual(model.title, "Recovered")
            failureFromFirst("retired failure")
            XCTAssertNil(model.playbackSource.error)
            source.push(report("Next"))
            XCTAssertEqual(model.title, "Next")
        }
    }

    func testCancelledTickCannotPollOrAdvanceReplacementCadence() throws {
        try withMedia { model, controller, _, scheduler in
            let old = try XCTUnwrap(scheduler.tokens.first)
            var checks = 0
            controller.refreshDisplayPower = { checks += 1 }
            controller.setAllDisplaysAsleep(true)
            controller.stop()
            XCTAssertFalse(old.token.isRunning)
            old.action()
            XCTAssertEqual(checks, 0)
            controller.setAllDisplaysAsleep(false)
            controller.start()
            let sample = model.progress.snapshot
            old.action()
            XCTAssertEqual(checks, 0)
            XCTAssertEqual(model.progress.snapshot, sample)
            scheduler.fire()
            XCTAssertEqual(checks, 1, "the first live tick still samples power")
        }
    }

    private func checkQueuedDeviceEnable(restartPolling: Bool) async throws {
        let suite = "valora.retired-devices." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "bluetoothEnabled")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        // Count attempts before starting any asynchronous read. A denied gate
        // also prevents a second attempt from being hidden behind a busy query.
        var attempts = 0
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(),
            sound: ConnectivitySoundSpy(), authorizationGate: { attempts += 1; return false })
        defer { withExtendedLifetime(model) { controller.stop() } }
        controller.start()
        model.settings.bluetoothEnabled = true
        controller.stop()
        controller.start(polling: restartPolling)
        let expected = restartPolling ? 1 : 0
        XCTAssertEqual(attempts, expected)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        XCTAssertEqual(attempts, expected, "the old enable must not query the new session")
        controller.refresh()
        XCTAssertEqual(attempts, expected + 1, "manual refresh still reaches the current gate")
    }

    func testQueuedDeviceEnableCannotPollAfterManualRestart() async throws {
        try await checkQueuedDeviceEnable(restartPolling: false)
    }

    func testQueuedDeviceEnableCannotDuplicateReplacementPoll() async throws {
        try await checkQueuedDeviceEnable(restartPolling: true)
    }
}

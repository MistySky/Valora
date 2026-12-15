import Combine
import Foundation
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class DesktopServicesTests: XCTestCase {
    @MainActor
    private final class Fixture: DesktopLockService {
        let suite = "valora.services." + UUID().uuidString
        let model: AppModel
        let source = PushSystem()
        let ticks = ManualMediaScheduler()
        let lockEvents = CurrentValueSubject<Bool, Never>(false)
        let provider = CodexUsageProvider(readLimits: { throw CodexUsageError.missingEngine })
        var asleep = false
        var hints: [DisplayPowerMonitor.ChangeHint] = []
        var lockChanges: [Bool] = []
        var stops = 0
        var readings = 0
        var cancellations = 0
        var waveforms: [Bool] = []
        var audioReads = 0
        var lockObservers = 0
        var creations = 0

        init(quota: Bool = false) {
            let prefs = UserDefaults(suiteName: suite)!
            prefs.set(["enableCodexUsage": quota, "enableLockScreen": true], forKey: "referenceSettingsUI")
            model = AppModel(settings: RevivalSettings(defaults: prefs))
            model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0,
                auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24, simulated: false)
            source.initial = SystemMediaSnapshot(["title": "Fixture", "bundleIdentifier": "test.source",
                "elapsedTimeMicros": 5_000_000, "durationMicros": 180_000_000, "playing": true])
        }

        private(set) lazy var controllers: DesktopControllers = {
            let media = MediaController(model, system: source, tickScheduler: ticks)
            let audio = AudioOutputController(model, volumeWriter: { _, _ in XCTFail(); return false },
                muteWriter: { _, _ in XCTFail(); return false }, readOutput: { [weak self] in
                    self?.audioReads += 1
                    return [:]
                })
            let bluetooth = ConnectivityController(model, source: EmptyConnectivitySource(),
                sound: ConnectivitySoundSpy(), authorizationGate: { XCTFail("No device reads expected"); return false })
            return DesktopControllers(model: model, media: media, audio: audio, bluetooth: bluetooth)
        }()

        func makeSession() -> DesktopServices {
            let power = DisplayPowerMonitor(readAllDisplaysAsleep: { [weak self] in
                self?.readings += 1
                return self?.asleep ?? false
            }, observeChanges: { [weak self] hint in
                self?.hints.append(hint)
                return { [weak self] in self?.cancellations += 1 }
            })
            let events = lockEvents.handleEvents(
                receiveSubscription: { [weak self] _ in self?.lockObservers += 1 },
                receiveCancel: { [weak self] in self?.lockObservers -= 1 })
            return DesktopServices(controllers: controllers, lockMusic: self, power: power,
                systemLocked: events.eraseToAnyPublisher(), makeProvider: { [unowned self] in
                    self.creations += 1
                    return self.provider
                }, setWaveformAsleep: { [weak self] in self?.waveforms.append($0) })
        }

        func setEnabled(_ enabled: Bool) { lockChanges.append(enabled) }
        func stop() {
            XCTAssertEqual(lockObservers, 0, "stop quota observation before the lock service publishes unlock")
            XCTAssertNil(controllers.media.refreshDisplayPower)
            stops += 1
            lockEvents.send(false)
        }

        isolated deinit { model.settings.defaults.removePersistentDomain(forName: suite) }
    }

    func testSessionOwnsOneSetOfListenersAndRetiresQueuedLockChanges() async {
        let f = Fixture()
        let session = f.makeSession()
        XCTAssertTrue(f.hints.isEmpty)
        XCTAssertEqual(f.audioReads, 0)
        XCTAssertEqual(f.source.starts, 0)
        session.start()
        session.start()
        XCTAssertEqual(f.lockChanges, [true])
        XCTAssertEqual(f.hints.count, 1)
        XCTAssertEqual(f.waveforms, [false])
        XCTAssertEqual(f.readings, 1)
        XCTAssertEqual(f.source.starts, 1)
        XCTAssertEqual(f.audioReads, 1)
        XCTAssertEqual(f.ticks.liveCount, 1)
        XCTAssertEqual(f.lockObservers, 0)
        f.model.settings.defaults.set(["enableLockScreen": false], forKey: "referenceSettingsUI")
        f.model.settings.reloadPreferences()
        session.stop()
        session.stop()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        XCTAssertEqual(f.lockChanges, [true])
        XCTAssertEqual(f.stops, 1)
        XCTAssertEqual(f.ticks.liveCount, 0)
        XCTAssertEqual(f.cancellations, 1)
        XCTAssertNil(f.source.onSnapshot)
        XCTAssertNil(f.source.onError)
        f.controllers.audio.refresh()
        f.hints.first?()
        XCTAssertEqual(f.audioReads, 1)
        XCTAssertEqual(f.readings, 1)
    }

    func testSleepingSessionHandsOffToAwakeSessionWithoutReplayingOldHints() throws {
        let f = Fixture(quota: true)
        f.asleep = true
        let first = f.makeSession()
        first.start()
        let firstHint = try XCTUnwrap(f.hints.first)
        XCTAssertEqual(f.waveforms, [true])
        XCTAssertEqual(f.creations, 0)
        XCTAssertEqual(f.lockObservers, 1)
        first.stop()
        XCTAssertEqual(f.creations, 0)
        XCTAssertEqual(f.lockObservers, 0)

        f.asleep = false
        let second = f.makeSession()
        second.start()
        defer { second.stop() }
        XCTAssertEqual(f.waveforms, [true, false])
        XCTAssertEqual(f.creations, 1)
        XCTAssertTrue(f.provider.isRunningForTest)
        let readings = f.readings
        first.start()
        first.stop()
        firstHint()
        XCTAssertEqual(f.readings, readings)
        XCTAssertEqual(f.ticks.liveCount, 1)
        XCTAssertEqual(f.lockObservers, 1)
        let anchor = Date(timeIntervalSince1970: 1)
        f.model.setElapsed(5, sampledAt: anchor)
        f.ticks.fire()
        XCTAssertGreaterThan(f.model.progress.sampledAt, anchor)
        f.lockEvents.send(true)
        XCTAssertFalse(f.provider.isRunningForTest)
        second.stop()
        XCTAssertFalse(f.provider.isRunningForTest)
        XCTAssertEqual(f.lockObservers, 0)
    }

    func testTeardownStopsTheStartedControllerEvenAfterTheCommandRouteChanges() {
        let f = Fixture()
        let session = f.makeSession()
        XCTAssertTrue(f.controllers.media === f.model.media)
        session.start()
        XCTAssertNotNil(f.source.onSnapshot)
        let source = PushSystem()
        let replacement = MediaController(f.model, system: source, tickScheduler: ManualMediaScheduler())
        f.model.media = replacement
        replacement.start()
        defer { replacement.stop() }
        session.stop()
        XCTAssertNil(f.source.onSnapshot)
        XCTAssertNil(f.source.onError)
        XCTAssertEqual(f.ticks.liveCount, 0)
        XCTAssertNotNil(source.onSnapshot)
        XCTAssertTrue(f.model.media === replacement)
    }

    func testReleasingRunningSessionCancelsObserversWithoutOwnerCycle() {
        let f = Fixture(quota: true)
        var session: DesktopServices? = f.makeSession()
        session?.start()
        XCTAssertTrue(f.provider.isRunningForTest)
        session = nil
        XCTAssertEqual(f.stops, 1)
        XCTAssertEqual(f.cancellations, 1)
        XCTAssertEqual(f.ticks.liveCount, 0)
        XCTAssertEqual(f.lockObservers, 0)
        XCTAssertFalse(f.provider.isRunningForTest)
    }
}

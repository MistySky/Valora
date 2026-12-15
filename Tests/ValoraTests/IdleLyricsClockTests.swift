import AppKit
import Combine
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class IdleLyricsClockTests: XCTestCase {
    private let anchor = Date(timeIntervalSince1970: 1_000_000)

    private func input() -> NativeLyricsRowSnapshot {
        NativeLyricsRowSnapshot(identity: nil, timeline: LyricTimeline(lines: [
            LyricLine(start: 2, text: "甲", words: [LyricWord(text: "甲", start: 2, duration: 2)]),
            LyricLine(start: 4, text: "乙"),
            LyricLine(start: 8, text: "丙", words: [LyricWord(text: "丙", start: 8, duration: 2)])
        ]), elapsed: 0, sampledAt: anchor, rate: 1, playing: true, duration: 60,
            width: 200, textBackend: .coreText, switchAnimation: false)
    }

    func testSwiftUIStopsForEmptyTimelineAndHonorsIndependentLockVisibility() throws {
        let suite = "valora.lyrics.power." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        let desktop = CompactLyricsView(model: model, width: 200)
        let lock = CompactLyricsView(model: model, width: 200, active: true)
        let hiddenLock = CompactLyricsView(model: model, width: 200, active: false)
        model.playing = true
        XCTAssertTrue(desktop.timelinePaused)
        model.lyrics = LyricsDisplayState(status: .ready, timeline: LyricTimeline(lines: []))
        XCTAssertTrue(lock.timelinePaused)
        model.lyrics = LyricsDisplayState(status: .ready, timeline: input().timeline)
        XCTAssertFalse(desktop.timelinePaused, "A prelude still has a future line")
        XCTAssertTrue(hiddenLock.timelinePaused)
        model.notchSurfaceOnScreen = false
        XCTAssertTrue(desktop.timelinePaused)
        XCTAssertFalse(lock.timelinePaused)
        let revision = model.lyricsRevision
        var invalidations = 0
        let changes = model.objectWillChange.sink { _ in invalidations += 1 }
        model.lyricsDisplayPower.setAsleep(true)
        XCTAssertTrue(lock.timelinePaused)
        model.lyricsDisplayPower.setAsleep(false)
        changes.cancel()
        XCTAssertEqual(invalidations, 0)
        XCTAssertEqual(model.lyricsRevision, revision)
        XCTAssertFalse(lock.timelinePaused)
        XCTAssertTrue(desktop.timelinePaused)
        model.notchSurfaceOnScreen = true
        XCTAssertFalse(desktop.timelinePaused)
        model.playbackRate = 0
        XCTAssertTrue(desktop.timelinePaused)
        model.playbackRate = 1
        model.playing = false
        XCTAssertTrue(lock.timelinePaused)
    }

    func testSleepCancelsFrameAndBoundaryTimersAndWakeSamplesCurrentLine() {
        let power = LyricsDisplayPower()
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        var now = anchor.addingTimeInterval(2.5)
        view.debugNow = { now }
        view.bindDisplayPower(power)
        view.setActive(true)
        view.apply(input())
        XCTAssertTrue(view.debugIsClockRunning)
        let fill = view.debugFill
        let frames = view.frameTicks
        power.setAsleep(true)
        XCTAssertTrue(view.diagnosticActive)
        XCTAssertFalse(view.debugIsClockRunning)
        XCTAssertFalse(view.debugHasBoundaryWake)
        now = anchor.addingTimeInterval(5)
        #if DEBUG
        NativeLyricsRowClock.shared.debugFire()
        #endif
        XCTAssertEqual(view.frameTicks, frames)
        XCTAssertEqual(view.debugFill, fill)
        XCTAssertEqual(view.debugLine?.text, "甲")
        power.setAsleep(false)
        XCTAssertEqual(view.frameTicks, frames + 1)
        XCTAssertEqual(view.debugLine?.text, "乙")
        XCTAssertTrue(view.debugHasBoundaryWake)
        power.setAsleep(true)
        XCTAssertFalse(view.debugHasBoundaryWake)
        view.apply(input())
        XCTAssertFalse(view.debugHasBoundaryWake, "A new report cannot restart a sleeping timer")
        now = anchor.addingTimeInterval(8.5)
        power.setAsleep(false)
        XCTAssertTrue(view.debugIsClockRunning)
        XCTAssertEqual(view.debugLine?.text, "丙")
        XCTAssertGreaterThan(view.debugFill, 0)
        XCTAssertNil(view.window)
        XCTAssertEqual(view.captureWindowCreations, 0)
    }

    func testEndOfFinalWordRendersFullyThenSleepsUntilSeekOrNewTimeline() {
        let view = NativeLyricsRowView(frame: NSRect(x: 0, y: 0, width: 200, height: 17))
        defer { view.stop() }
        var now = anchor.addingTimeInterval(9.95)
        view.debugNow = { now }
        view.setActive(true)
        var snapshot = input()
        view.apply(snapshot)
        let nearEnd = view.debugFill
        XCTAssertTrue(view.debugIsClockRunning)
        now = anchor.addingTimeInterval(10)
        view.render(at: now)
        let full = view.debugFill
        XCTAssertGreaterThan(full, nearEnd)
        XCTAssertFalse(view.debugIsClockRunning)
        XCTAssertFalse(view.debugHasBoundaryWake)
        let ticks = view.frameTicks
        #if DEBUG
        NativeLyricsRowClock.shared.debugFire()
        #endif
        XCTAssertEqual(view.frameTicks, ticks)
        snapshot.sampledAt = now
        snapshot.elapsed = 9
        view.apply(snapshot)
        XCTAssertTrue(view.debugIsClockRunning)
        XCTAssertEqual(view.debugFill, full / 2, accuracy: 0.001)
        snapshot.elapsed = 11
        view.apply(snapshot)
        XCTAssertEqual(view.debugFill, full)
        XCTAssertFalse(view.debugIsClockRunning)
        snapshot.timeline = LyricTimeline(lines: (snapshot.timeline?.lines ?? []) + [
            LyricLine(start: 12, text: "下一句")
        ])
        view.apply(snapshot)
        XCTAssertTrue(view.debugIsClockRunning, "a real successor keeps its original handoff")
        now = now.addingTimeInterval(1)
        view.render(at: now)
        XCTAssertEqual(view.debugLine?.text, "下一句")
        XCTAssertNil(view.window)
    }

    func testSleepingMountPreservesPreludeAndDoesNotReactivateHiddenOrRetiredRow() {
        let power = LyricsDisplayPower()
        power.setAsleep(true)
        let view = NativeLyricsRowView(frame: .zero)
        defer { view.stop() }
        var now = anchor
        view.debugNow = { now }
        view.bindDisplayPower(power)
        view.setActive(true)
        view.apply(input())
        XCTAssertNil(view.debugLine)
        XCTAssertFalse(view.debugHasBoundaryWake)
        power.setAsleep(false)
        XCTAssertTrue(view.debugHasBoundaryWake)
        power.setAsleep(true)
        view.setActive(false)
        now = anchor.addingTimeInterval(3)
        power.setAsleep(false)
        XCTAssertFalse(view.debugIsClockRunning)
        XCTAssertFalse(view.debugHasBoundaryWake)
        view.setActive(true)
        XCTAssertTrue(view.debugIsClockRunning)
        XCTAssertEqual(view.debugLine?.text, "甲")
        var empty = input()
        empty.timeline = LyricTimeline(lines: [])
        view.apply(empty)
        XCTAssertNil(view.debugLine)
        XCTAssertFalse(view.debugIsClockRunning)
        XCTAssertFalse(view.debugHasBoundaryWake)
        view.apply(input())
        view.retireForTransition()
        let frames = view.frameTicks
        power.setAsleep(true)
        power.setAsleep(false)
        XCTAssertEqual(view.frameTicks, frames)
        XCTAssertFalse(view.debugIsClockRunning)
    }

    private final class LockStub: DesktopLockService {
        func setEnabled(_ enabled: Bool) {}
        func stop() {}
    }

    func testSessionSyncsInitialSleepRestoresAnchorFirstAndRecoversAfterMonitoringStops() throws {
        let suite = "valora.lyrics.session." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.settings.bluetoothEnabled = false
        let ticks = ManualMediaScheduler()
        let source = PushSystem()
        source.initial = SystemMediaSnapshot(["title": "Fixture", "bundleIdentifier": "test",
            "elapsedTimeMicros": 5_000_000, "durationMicros": 60_000_000, "playing": true])
        let media = MediaController(model, system: source, tickScheduler: ticks)
        let audio = AudioOutputController(model, volumeWriter: { _, _ in false },
            muteWriter: { _, _ in false }, readOutput: { [:] })
        let bluetooth = ConnectivityController(model, source: EmptyConnectivitySource(),
            sound: ConnectivitySoundSpy(), authorizationGate: { false })
        let controllers = DesktopControllers(model: model, media: media, audio: audio, bluetooth: bluetooth)
        var asleep = true
        var observations = 0
        let power = DisplayPowerMonitor(readAllDisplaysAsleep: { asleep }, observeChanges: { _ in
            observations += 1
            return { observations -= 1 }
        })
        let session = DesktopServices(controllers: controllers, lockMusic: LockStub(), power: power,
            systemLocked: Just(false).eraseToAnyPublisher(), makeProvider: {
                XCTFail("Quota demand should stay off")
                return CodexUsageProvider(readLimits: { throw CodexUsageError.missingEngine })
            }, setWaveformAsleep: { _ in })
        session.start()
        defer { session.stop() }
        XCTAssertTrue(model.lyricsDisplayPower.asleep)
        model.setElapsed(1, sampledAt: anchor)
        var wakeAnchor: Date?
        let changes = model.lyricsDisplayPower.$asleep.sink {
            if !$0 { wakeAnchor = model.progress.sampledAt }
        }
        asleep = false
        ticks.fire() // Missed the wake hint. The media tick still reconciles power.
        changes.cancel()
        XCTAssertGreaterThan(try XCTUnwrap(wakeAnchor), anchor)
        asleep = true
        power.refresh()
        XCTAssertTrue(model.lyricsDisplayPower.asleep)
        model.settings.nowPlayingEnabled = false
        XCTAssertEqual(observations, 0)
        asleep = false
        model.settings.nowPlayingEnabled = true
        XCTAssertEqual(observations, 1)
        XCTAssertFalse(model.lyricsDisplayPower.asleep)
    }
}

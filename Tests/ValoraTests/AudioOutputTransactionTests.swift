import Combine
import Foundation
import XCTest
@testable import Valora

@MainActor
final class AudioOutputTransactionTests: XCTestCase {
    @MainActor
    private final class Step: AudioWriteTask {
        let delay: TimeInterval
        let fire: @MainActor () -> Void
        private(set) var cancelled = false

        init(delay: TimeInterval, fire: @escaping @MainActor () -> Void) {
            self.delay = delay
            self.fire = fire
        }
        func cancel() { cancelled = true }
    }

    @MainActor
    private final class Device: AudioWriteScheduling {
        enum Write: Equatable {
            case level(String, Double)
            case mute(String, Bool)
        }
        var uid = "a"
        var level = 0.2
        var muted = true
        var canMute = true
        var volumeSucceeds = true
        var muteSucceeds = true
        var writes: [Write] = []
        var reads = 0
        var steps: [Step] = []

        func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AudioWriteTask {
            let step = Step(delay: seconds, fire: action)
            steps.append(step)
            return step
        }

        // Deliberately allow a cancelled callback to arrive after its replacement.
        func next() throws -> Step {
            let step = try XCTUnwrap(steps.first)
            steps.removeFirst()
            return step
        }

        func snapshot() -> [AnyHashable: Any] {
            reads += 1
            return ["uid": uid, "name": "Device \(uid)", "volume": level,
                    "muted": muted, "canMute": canMute, "canSetVolume": true]
        }

        func writeLevel(_ expectedUID: String, _ value: Double) -> Bool {
            writes.append(.level(expectedUID, value))
            guard uid == expectedUID, volumeSucceeds else { return false }
            level = value
            return true
        }

        func writeMute(_ expectedUID: String, _ value: Bool) -> Bool {
            writes.append(.mute(expectedUID, value))
            guard uid == expectedUID, canMute, muteSucceeds else { return false }
            muted = value
            return true
        }
    }

    private func withDevice(_ body: (Device, AppModel, AudioOutputController) throws -> Void) throws {
        let suite = "valora.audio-transaction.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "enableNowPlaying")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        let device = Device()
        let audio = AudioOutputController(model, volumeWriter: { device.writeLevel($0, $1) },
            muteWriter: { device.writeMute($0, $1) }, scheduler: device, readOutput: { device.snapshot() })
        audio.start()
        defer { audio.stop() }
        try body(device, model, audio)
    }

    func testReleasingAudioOwnerCancelsPendingWriteAndRejectsLateCallback() throws {
        let suite = "valora.audio-release.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "enableNowPlaying")
        let device = Device()
        let pending: Step
        weak var retired: AudioOutputController?
        do {
            let model = AppModel(settings: RevivalSettings(defaults: defaults))
            model.audio = AudioOutputController(model, volumeWriter: { device.writeLevel($0, $1) },
                muteWriter: { device.writeMute($0, $1) }, scheduler: device, readOutput: { device.snapshot() })
            retired = model.audio
            model.audio.start()
            model.audio.setVolume(0.6, expectedUID: "a")
            pending = try device.next()
            XCTAssertFalse(pending.cancelled)
            withExtendedLifetime(model) {}
        }
        XCTAssertNil(retired)
        XCTAssertTrue(pending.cancelled)
        pending.fire()
        XCTAssertTrue(device.writes.isEmpty)
        XCTAssertTrue(device.steps.isEmpty)
        XCTAssertEqual(device.reads, 1)
    }

    func testSliderPublishesOneConsistentStateAndSkipsIdenticalFeedback() throws {
        try withDevice { device, model, audio in
            var outputs: [AudioOutputState] = []
            let changes = model.$output.dropFirst().sink { outputs.append($0) }
            defer { changes.cancel() }
            audio.setVolume(0.55, expectedUID: "a")
            XCTAssertEqual(outputs, [model.output])
            XCTAssertFalse(model.output.muted)
            let old = try device.next()
            audio.setVolume(0.55, expectedUID: "a")
            XCTAssertEqual(outputs.count, 1)
            XCTAssertTrue(old.cancelled, "identical feedback must still replace the pending write")
            try device.next().fire()
            XCTAssertEqual(device.writes, [.level("a", 0.55), .mute("a", false)])
            try device.next().fire()
            XCTAssertEqual(outputs.count, 1)
        }
    }

    func testVolumeOnlyRefreshDoesNotRepublishOutputName() throws {
        try withDevice { device, model, audio in
            var names: [String] = []
            let changes = model.$audioOutput.dropFirst().sink { names.append($0) }
            defer { changes.cancel() }
            device.level = 0.45
            audio.refresh()
            XCTAssertEqual(model.output.volume, 0.45)
            XCTAssertEqual(names, [])
            device.uid = "b"
            audio.refresh()
            XCTAssertEqual(names, ["Device b"])
        }
    }

    func testMutedDragCoalescesAndClearsMuteOnlyAfterSuccessfulVolumeWrite() throws {
        try withDevice { device, model, audio in
            let speed = model.settings.volumePreferences.speed
            audio.setVolume(0.45, expectedUID: "a")
            let first = try device.next()
            XCTAssertFalse(model.output.muted)
            audio.refresh()
            audio.setVolume(0.6, expectedUID: "a")
            XCTAssertTrue(first.cancelled)
            first.fire()
            XCTAssertTrue(device.writes.isEmpty)
            let last = try device.next()
            XCTAssertEqual(last.delay, speed.writeDelay)
            last.fire()
            XCTAssertEqual(device.writes, [.level("a", 0.6), .mute("a", false)])
            let refresh = try device.next()
            XCTAssertEqual(refresh.delay, speed.refreshDelay)
            refresh.fire()
            XCTAssertEqual(model.output.volume, 0.6)
            XCTAssertFalse(model.output.muted)
        }
    }

    func testStaleWriteAndRefreshCannotConsumeAnIdenticalNewTarget() throws {
        try withDevice { device, _, audio in
            audio.setVolume(0.5, expectedUID: "a")
            let discarded = try device.next()
            audio.setVolume(0.5, expectedUID: "a")
            discarded.fire()
            XCTAssertTrue(device.writes.isEmpty)
            try device.next().fire()
            let oldRefresh = try device.next()
            audio.setVolume(0.5, expectedUID: "a")
            XCTAssertTrue(oldRefresh.cancelled)
            oldRefresh.fire()
            XCTAssertEqual(device.reads, 1)
            try device.next().fire()
            XCTAssertEqual(device.writes, [.level("a", 0.5), .mute("a", false), .level("a", 0.5)])
        }
    }

    func testDeviceSwitchDiscardsOptimisticStateAndPendingUnmute() throws {
        try withDevice { device, model, audio in
            audio.setVolume(0.6, expectedUID: "a")
            let old = try device.next()
            device.uid = "b"
            device.level = 0.1
            audio.refresh()
            XCTAssertEqual(model.output.volume, 0.1)
            XCTAssertTrue(model.output.muted)
            XCTAssertTrue(old.cancelled)
            device.uid = "a"
            audio.refresh()
            old.fire()
            XCTAssertTrue(device.writes.isEmpty)
        }
    }

    func testVolumeFailureLeavesDeviceMutedAndRestoresItsLevel() throws {
        try withDevice { device, model, audio in
            device.volumeSucceeds = false
            audio.setVolume(0.9, expectedUID: "a")
            try device.next().fire()
            try device.next().fire()
            XCTAssertEqual(device.writes, [.level("a", 0.9)])
            XCTAssertTrue(model.output.muted)
            XCTAssertEqual(model.output.volume, 0.2)
        }
    }

    func testUnmuteFailureIsReconciledAndRetriedOnlyOnUserInput() throws {
        try withDevice { device, model, audio in
            device.muteSucceeds = false
            audio.setVolume(0.3, expectedUID: "a")
            try device.next().fire()
            try device.next().fire()
            XCTAssertTrue(model.output.muted)
            XCTAssertTrue(device.steps.isEmpty)
            device.muteSucceeds = true
            audio.setVolume(0.4, expectedUID: "a")
            try device.next().fire()
            XCTAssertFalse(device.muted)
        }
    }

    func testZeroTargetAndReadOnlyMuteNeverClearHardwareMute() throws {
        try withDevice { device, _, audio in
            audio.setVolume(0.8, expectedUID: "a")
            let first = try device.next()
            audio.setVolume(0, expectedUID: "a")
            first.fire()
            try device.next().fire()
            device.canMute = false
            try device.next().fire()
            audio.setVolume(0.4, expectedUID: "a")
            try device.next().fire()
            XCTAssertEqual(device.writes, [.level("a", 0), .level("a", 0.4)])
        }
    }

    func testExplicitMuteSupersedesPendingSliderWrite() throws {
        try withDevice { device, model, audio in
            audio.setVolume(0.8, expectedUID: "a")
            let old = try device.next()
            audio.toggleMute()
            old.fire()
            XCTAssertTrue(model.output.muted)
            XCTAssertEqual(device.writes, [.mute("a", true)])
        }
    }

    func testDisablingMusicRejectsEvenAnAlreadyDequeuedWrite() throws {
        try withDevice { device, model, audio in
            audio.setVolume(0.6, expectedUID: "a")
            let old = try device.next()
            model.settings.nowPlayingEnabled = false
            XCTAssertTrue(old.cancelled)
            old.fire()
            XCTAssertTrue(device.writes.isEmpty)
            XCTAssertTrue(device.steps.isEmpty)
        }
    }
}

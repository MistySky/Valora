import AppKit
import Combine
import Foundation
import Observation
import SwiftUI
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
            let audio = AudioOutputController(model, volumeWriter: { device.writeLevel($0, $1) },
                muteWriter: { device.writeMute($0, $1) }, scheduler: device, readOutput: { device.snapshot() })
            model.audio = audio
            retired = audio
            audio.start()
            model.setVolume(0.6, expectedUID: "a")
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

    func testSliderAndDeviceFeedbackDoNotInvalidateUnrelatedViews() throws {
        try withDevice { device, model, audio in
            var globalUpdates = 0
            let token = model.objectWillChange.sink { globalUpdates += 1 }
            defer { token.cancel() }
            audio.setVolume(0.55, expectedUID: "a")
            try device.next().fire()
            try device.next().fire()
            device.level = 0.7
            audio.refresh()
            audio.toggleMute()
            XCTAssertEqual(model.output.volume, 0.7)
            XCTAssertTrue(model.output.muted)
            XCTAssertEqual(globalUpdates, 0)
            model.showsOutputVolume = true
            XCTAssertEqual(globalUpdates, 1, "expansion still changes player geometry")
        }
    }

    // Observation callbacks are one-shot. Register again at each boundary so
    // a duplicate write or delayed readback cannot hide behind an earlier one.
    @MainActor
    private final class Change {
        private(set) var fired = false
        init(_ read: () -> Void) {
            withObservationTracking(read) {
                MainActor.assumeIsolated { self.fired = true }
            }
        }
    }

    func testSliderPublishesOneConsistentStateAndSkipsIdenticalFeedback() throws {
        try withDevice { device, model, audio in
            let route = Change { _ = model.audioOutputStore.route }
            let slider = Change { _ = model.output }
            audio.setVolume(0.55, expectedUID: "a")
            XCTAssertTrue(slider.fired)
            XCTAssertEqual(model.output.volume, 0.55)
            XCTAssertFalse(model.output.muted)
            let duplicate = Change { _ = model.output }
            let old = try device.next()
            audio.setVolume(0.55, expectedUID: "a")
            XCTAssertFalse(duplicate.fired)
            XCTAssertTrue(old.cancelled, "identical feedback must still replace the pending write")
            try device.next().fire()
            XCTAssertEqual(device.writes, [.level("a", 0.55), .mute("a", false)])
            try device.next().fire()
            XCTAssertFalse(duplicate.fired)
            XCTAssertFalse(route.fired)
        }
    }

    func testMountedVolumeRowReflectsLocalAndDeviceChangesWithoutGlobalUpdates() throws {
        try withDevice { device, model, audio in
            model.audio = audio
            let row = OutputVolumeView(model: model).frame(width: 260, height: 24).background(.black)
            let renderer = ImageRenderer(content: row)
            renderer.scale = 1
            @MainActor func track(_ x: Int) throws -> CGFloat {
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                XCTAssertEqual(image.pixelsWide, 260)
                XCTAssertEqual(image.pixelsHigh, 24)
                return try XCTUnwrap(image.colorAt(x: x, y: 12)?.usingColorSpace(.sRGB)).redComponent
            }
            // ImageRenderer caches its previous frame until SwiftUI processes
            // the observation. Wait for invalidation, with no fixed frame delay.
            @MainActor func update(_ change: () -> Void) {
                let invalidated = expectation(description: "volume row invalidated")
                let observation = renderer.objectWillChange.first().sink { invalidated.fulfill() }
                defer { observation.cancel() }
                change()
                wait(for: [invalidated], timeout: 1)
            }
            let empty = try track(130)
            let token = model.objectWillChange.sink { XCTFail("Slider feedback escaped into AppModel") }
            defer { token.cancel() }
            update { audio.setVolume(0.75, expectedUID: "a") }
            XCTAssertGreaterThan(try track(130), empty + 0.1)
            XCTAssertEqual(try track(210), empty, accuracy: 0.03)
            try device.next().fire()
            try device.next().fire()
            device.level = 0.25
            update { audio.refresh() }
            XCTAssertEqual(try track(130), empty, accuracy: 0.03)
            XCTAssertGreaterThan(try track(60), empty + 0.1)
        }
    }

    func testRouteUpdatesOnSameNameDeviceReplacementAndLateModelIdentification() throws {
        try withDevice { _, model, _ in
            let initial = model.audioOutputStore.route
            let device = Change { _ = model.audioOutputStore.route }
            let slider = Change { _ = model.output }
            model.output.uid = "other"
            XCTAssertTrue(device.fired)
            XCTAssertTrue(slider.fired)
            XCTAssertEqual(model.audioOutputStore.route.name, initial.name)
            XCTAssertEqual(model.audioOutputStore.route.uid, "other")

            let icon = Change { _ = model.audioOutputStore.route }
            model.output.modelUID = "2014 4c"
            XCTAssertTrue(icon.fired)
            XCTAssertEqual(model.audioOutputStore.route.symbol, "airpods.pro")
            let sameIcon = Change { _ = model.audioOutputStore.route }
            let controls = Change { _ = model.output }
            model.output.canSetVolume = false
            XCTAssertTrue(controls.fired)
            XCTAssertFalse(sameIcon.fired)
        }
    }

    func testVolumeOnlyRefreshDoesNotRepublishOutputName() throws {
        try withDevice { device, model, audio in
            var names: [String] = []
            let changes = model.connection.$outputName.dropFirst().sink { names.append($0) }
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

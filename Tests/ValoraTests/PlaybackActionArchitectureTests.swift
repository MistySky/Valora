import Foundation
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class PlaybackActionArchitectureTests: XCTestCase {
    private func withModel(_ body: (AppModel) throws -> Void) throws {
        let suite = "valora.playback.actions." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "enableNowPlaying")
        try body(AppModel(settings: RevivalSettings(defaults: defaults)))
    }

    func testActionsBeforeControllerInstallationLeaveStateUntouched() throws {
        try withModel { model in
            model.previewMode = true
            model.duration = 60
            model.elapsed = 8
            model.playing = true
            model.output = AudioOutputState(uid: "fixture", volume: 0.6, canMute: true, canSetVolume: true)
            let output = model.output
            let anchor = model.progress.snapshot
            model.send(.playPause)
            model.send(.previous)
            model.send(.next)
            model.seek(to: 32)
            model.refreshAudioOutput()
            model.setVolume(0.3, expectedUID: output.uid)
            model.toggleMute()
            XCTAssertTrue(model.playing)
            XCTAssertEqual(model.progress.snapshot, anchor)
            XCTAssertEqual(model.output, output)
            XCTAssertNil(model.playbackSource.error)
            XCTAssertNil(model.media)
            XCTAssertNil(model.audio)
        }
    }

    func testPreviewUsesLocalPlayAndClampedSeekWithoutContactingSource() throws {
        try withModel { model in
            let source = PushSystem()
            model.previewMode = true
            model.duration = 60
            model.playing = false
            model.media = MediaController(model, system: source, tickScheduler: ManualMediaScheduler())
            model.send(.playPause)
            XCTAssertTrue(model.playing)
            model.send(.previous)
            model.send(.next)
            XCTAssertTrue(model.playing)
            model.seek(to: 62)
            XCTAssertEqual(model.elapsed, 60)
            model.seek(to: .nan)
            XCTAssertEqual(model.elapsed, 60)
            XCTAssertEqual(source.starts, 0)
            XCTAssertTrue(source.commands.isEmpty)
        }
    }

    func testTypedCommandsPreserveAdapterNumbersAndRespectSkipPolicy() throws {
        XCTAssertEqual(MediaCommand.playPause.rawValue, 2)
        XCTAssertEqual(MediaCommand.next.rawValue, 4)
        XCTAssertEqual(MediaCommand.previous.rawValue, 5)
        XCTAssertNil(MediaCommand(rawValue: 3))
        try withModel { model in
            let source = PushSystem()
            source.initial = try XCTUnwrap(SystemMediaSnapshot([
                "bundleIdentifier": "test.player", "title": "Track", "playing": false,
                "durationMicros": 60_000_000, "prohibitsSkip": true
            ]))
            let media = MediaController(model, system: source, tickScheduler: ManualMediaScheduler())
            model.media = media
            media.start()
            defer { media.stop() }
            model.send(.next)
            model.send(.previous)
            XCTAssertTrue(source.commands.isEmpty)
            model.send(.playPause)
            XCTAssertTrue(model.playing)
            model.seek(to: 12.5)
            XCTAssertEqual(source.commands, [["send", "2"], ["seek", "12500000"]])
        }
    }

    func testVolumeActionsForwardDeviceIdentityAndRefreshToInjectedOutput() throws {
        try withModel { model in
            var muted = false
            var level = 0.2
            let audio = AudioOutputController(model, volumeWriter: { _, _ in
                XCTFail("Mute should cancel the pending volume change")
                return false
            }, muteWriter: { uid, value in
                XCTAssertEqual(uid, "fixture")
                muted = value
                return true
            }, readOutput: {
                ["uid": "fixture", "volume": level, "muted": muted, "canMute": true, "canSetVolume": true]
            })
            model.audio = audio
            audio.start()
            defer { audio.stop() }
            level = 0.5
            model.refreshAudioOutput()
            XCTAssertEqual(model.output.volume, 0.5)
            model.setVolume(0.9, expectedUID: "stale")
            XCTAssertEqual(model.output.volume, 0.5)
            model.setVolume(0.9, expectedUID: "fixture")
            XCTAssertEqual(model.output.volume, 0.9)
            model.toggleMute()
            XCTAssertTrue(muted)
            XCTAssertTrue(model.output.muted)
            XCTAssertEqual(model.output.volume, 0.5)
        }
    }
}

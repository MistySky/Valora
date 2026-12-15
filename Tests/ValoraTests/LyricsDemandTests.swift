import Combine
import Foundation
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class LyricsDemandTests: XCTestCase {
    private struct Provider: LyricsProviding {
        func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult { .noLyrics }
    }

    private func makeModel() throws -> (AppModel, String) {
        let suite = "valora.lyric-demand." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(["showLyrics": true], forKey: "referenceSettingsUI")
        defaults.set(true, forKey: "enableNowPlaying")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.title = "Track"
        model.artist = "Artist"
        model.album = "Album"
        model.duration = 180
        return (model, suite)
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { finished.resume() }
        }
    }

    func testAppearancePreferencesAndRepeatedSwitchValuesDoNotScheduleDemand() throws {
        let (model, suite) = try makeModel()
        defer { model.settings.defaults.removePersistentDomain(forName: suite) }
        var changes = 0
        let token = LyricsDemand.surfaceChanges(in: model).sink { changes += 1 }
        defer { token.cancel() }
        func setPreferences(_ values: [String: Any]) {
            model.settings.defaults.set(values, forKey: "referenceSettingsUI")
            model.settings.reloadPreferences()
        }
        model.settings.nowPlayingEnabled = true
        setPreferences(["showLyrics": true, "progressStyle": "Colored", "playSoundOnLock": true])
        XCTAssertEqual(model.settings.musicPreferences.progressStyle, .colored)
        XCTAssertEqual(changes, 0)

        setPreferences(["showLyrics": true, "lockScreenLyrics": true])
        XCTAssertEqual(changes, 1)
        setPreferences(["showLyrics": false, "lockScreenLyrics": true])
        XCTAssertEqual(changes, 2)
        setPreferences(["lockScreenLyrics": true, "enableLockScreen": false])
        XCTAssertEqual(changes, 3)
        model.settings.nowPlayingEnabled = false
        XCTAssertEqual(changes, 4)
    }

    func testOnlyEffectiveVisibilityAndDistinctTrackFieldsScheduleMetadata() throws {
        let (model, suite) = try makeModel()
        defer { model.settings.defaults.removePersistentDomain(forName: suite) }
        var changes = 0
        let token = LyricsDemand.metadataChanges(in: model).sink { changes += 1 }
        defer { token.cancel() }
        model.title = "Track"
        model.artist = "Artist"
        model.album = "Album"
        model.duration = 180
        model.playbackSource.bundleIdentifier = "test.player"
        model.playbackSource.frontmostBundleIdentifier = "test.player"
        model.playbackSource.frontmostBundleIdentifier = "test.editor"
        model.mediaIdle.update(.init(identity: "track", playing: true))
        model.mediaIdle.update(.init(identity: "track", playing: false, pointerInside: true))
        model.mediaIdle.update(.init(identity: "track", playing: false))
        XCTAssertTrue(model.mediaIdle.pending)
        XCTAssertEqual(changes, 0)

        let generation = model.mediaIdle.generation
        XCTAssertTrue(model.mediaIdle.expire(generation: generation))
        XCTAssertEqual(changes, 1)
        model.mediaIdle.update(.init(identity: "track", playing: true))
        XCTAssertEqual(changes, 2)
        model.artist = "Guest"
        model.album = "Live"
        model.duration = 200
        model.title = "Next"
        XCTAssertEqual(changes, 6)
    }

    func testCompleteSnapshotIsImmediateAndIndependentEditsUseCommittedValues() async throws {
        let (model, suite) = try makeModel()
        defer { model.settings.defaults.removePersistentDomain(forName: suite) }
        let controller = LyricsController(model: model, provider: Provider())
        controller.start()
        defer { controller.cancel() }
        model.title = "Next"
        model.album = "Live"
        controller.mediaMetadataChanged()
        XCTAssertEqual(model.lyrics.status, .loading)
        XCTAssertEqual(model.lyrics.identity?.title, "Next")
        XCTAssertEqual(model.lyrics.identity?.album, "Live")
        await drainMainQueue()

        model.artist = "Guest"
        await drainMainQueue()
        XCTAssertEqual(model.lyrics.identity?.artist, "Guest")
        model.duration = 201
        await drainMainQueue()
        XCTAssertEqual(model.lyrics.identity?.durationSeconds, 201)
    }

    func testLockTransitionAndHiddenDesktopStillHandOffToTheLockCard() async throws {
        let (model, suite) = try makeModel()
        defer { model.settings.defaults.removePersistentDomain(forName: suite) }
        let controller = LyricsController(model: model, provider: Provider())
        controller.start()
        defer { controller.cancel() }
        model.lockScreen.isSessionLocked = true
        model.lockScreen.indicator.beginLocking()
        await drainMainQueue()
        model.title = "During collapse"
        await drainMainQueue()
        XCTAssertEqual(model.lyrics.identity?.title, "During collapse")

        model.lockScreen.indicator.beginNeutralizing()
        await drainMainQueue()
        model.title = "While hidden"
        controller.mediaMetadataChanged()
        XCTAssertNil(model.lyrics.identity)
        model.screenHidden = true
        model.lockScreen.musicCardVisible = true
        model.settings.defaults.set(["lockScreenLyrics": true], forKey: "referenceSettingsUI")
        model.settings.reloadPreferences()
        await drainMainQueue()
        XCTAssertEqual(model.lyrics.identity?.title, "While hidden")
    }
}

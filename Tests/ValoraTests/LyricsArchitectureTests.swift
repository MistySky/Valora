import Foundation
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class LyricsArchitectureTests: XCTestCase {
    private struct OfflineClient: LyricsHTTPClient {
        func data(for request: URLRequest) async throws -> (Data, Int) {
            throw LyricsFetchError.requestFailed
        }
    }

    func testExistingDiskKeyStillServesTheExactDurationRequestOffline() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LyricsCache(directory: directory)
        let result = LyricsFetchResult.timed(LyricTimeline(lines: [LyricLine(start: 1, text: "甲")]))
        // The previous release hashed these exact UTF-8 bytes, including
        // the empty artist field and decomposed accent in the album name.
        let legacy = "曲名\u{0}\u{0}Cafe\u{301}\u{0}181"
        await cache.put(legacy, result: result)
        await cache.discardMemory()
        let request = LyricsRequest(title: "曲名", artist: "", album: "Cafe\u{301}", duration: 180.5)
        let service = QQMusicLyricsService(client: OfflineClient(), cache: cache)
        let actual = try await service.lyrics(for: request)
        XCTAssertEqual(actual, result)
        XCTAssertEqual(request.duration, 180.5)
        XCTAssertEqual(request.identity.durationSeconds, 181)
    }

    func testEmptySourceKeepsItsPresentationPrefixAndInvalidDurationUsesZero() {
        for duration in [Double.nan, .infinity, -1, 0] {
            let track = LyricsTrackIdentity(title: "A", artist: "B", album: "", duration: duration)
            XCTAssertEqual(track.cacheKey, "A\u{0}B\u{0}\u{0}0")
            XCTAssertEqual(track.presentationKey(source: ""), "\u{0}" + track.cacheKey)
        }
    }

    func testControllerAndRendererShareTrackFieldsButOnlyPresentationFollowsTheSource() throws {
        let suite = "valora.lyrics.identity." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showLyrics": true], forKey: "referenceSettingsUI")
        defaults.set(true, forKey: "enableNowPlaying")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.title = "T"
        model.artist = "Artist"
        model.album = "Live"
        model.duration = 180.1
        model.playbackSource.bundleIdentifier = "player"
        model.playbackSource.revisionIdentity = "one"
        let controller = LyricsController(model: model, provider: StaticLyricsProvider(result: .noLyrics))
        controller.start()
        defer { controller.cancel() }
        let request = model.lyricsRequest
        let revision = model.lyricsRevision
        XCTAssertEqual(model.lyrics.identity, request.identity)
        XCTAssertEqual(request.duration, 180.1)
        model.playbackSource.revisionIdentity = "two"
        model.duration = 180.49
        controller.mediaMetadataChanged()
        XCTAssertEqual(model.lyricsRequest.duration, 180.49)
        XCTAssertEqual(model.lyricsRevision, revision)
        #if VALORA_LYRICS_EXPERIMENT
        XCTAssertEqual(model.lyricsPresentationIdentity, "player\u{0}T\u{0}Artist\u{0}Live\u{0}180")
        #endif
        model.playbackSource.bundleIdentifier = "other"
        controller.mediaMetadataChanged()
        XCTAssertEqual(model.lyricsRevision, revision)
        #if VALORA_LYRICS_EXPERIMENT
        XCTAssertEqual(model.lyricsPresentationIdentity, "other\u{0}" + request.identity.cacheKey)
        #endif
        model.duration = 180.5
        controller.mediaMetadataChanged()
        XCTAssertEqual(model.lyrics.identity?.durationSeconds, 181)
        XCTAssertEqual(model.lyrics.identity, model.lyricsRequest.identity)
        XCTAssertNotEqual(model.lyricsRevision, revision)
    }
}

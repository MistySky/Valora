import Foundation
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class LyricsSessionLifetimeTests: XCTestCase {
    private final class Provider: LyricsProviding {
        func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult { .noLyrics }
    }

    private final class Factory {
        weak var latest: Provider?
        var count = 0

        func make() -> Provider {
            count += 1
            let provider = Provider()
            latest = provider
            return provider
        }
    }

    private func model(in suite: String) throws -> AppModel {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(["showLyrics": true], forKey: "referenceSettingsUI")
        defaults.set(true, forKey: "enableNowPlaying")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.title = "Track"
        model.artist = "Artist"
        model.duration = 180
        return model
    }

    private func settle(_ controller: LyricsController) async throws {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while controller.verificationTaskIsActive, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(controller.verificationTaskIsActive)
    }

    func testHiddenDesktopDefersCreationAndBriefGapsKeepTheSession() async throws {
        let suite = "valora.lyric-session." + UUID().uuidString
        let model = try model(in: suite)
        defer { model.settings.defaults.removePersistentDomain(forName: suite) }
        model.screenHidden = true
        let factory = Factory()
        let controller = LyricsController(model: model, makeProvider: { factory.make() })
        controller.start()
        XCTAssertEqual(factory.count, 0)
        model.screenHidden = false
        try await settle(controller)
        XCTAssertEqual(model.lyrics.status, .noLyrics)
        weak let first = factory.latest
        XCTAssertNotNil(first)
        model.screenHidden = true
        try await settle(controller)
        XCTAssertNotNil(first)
        model.title = ""
        model.artist = ""
        controller.mediaMetadataChanged()
        XCTAssertNotNil(first)
        model.title = "Next"
        model.artist = "Guest"
        model.screenHidden = false
        try await settle(controller)
        XCTAssertEqual(model.lyrics.identity?.title, "Next")
        XCTAssertEqual(factory.count, 1)
        controller.cancel()
        XCTAssertNil(first)
    }

    func testFullDisableReleasesProviderAndReenableCreatesOneFreshSession() async throws {
        let suite = "valora.lyric-session." + UUID().uuidString
        let model = try model(in: suite)
        defer { model.settings.defaults.removePersistentDomain(forName: suite) }
        let factory = Factory()
        let controller = LyricsController(model: model, makeProvider: { factory.make() })
        controller.start()
        defer { controller.cancel() }
        try await settle(controller)
        XCTAssertNotNil(factory.latest)
        model.settings.nowPlayingEnabled = false
        try await settle(controller)
        XCTAssertNil(factory.latest)
        model.settings.nowPlayingEnabled = true
        try await settle(controller)
        XCTAssertEqual(factory.count, 2)
        XCTAssertNotNil(factory.latest)
        model.settings.defaults.set(["showLyrics": false, "lockScreenLyrics": false], forKey: "referenceSettingsUI")
        model.settings.reloadPreferences()
        try await settle(controller)
        XCTAssertNil(factory.latest)
        XCTAssertEqual(model.lyrics, LyricsDisplayState())
    }

    func testDiscardKeepsDiskRecordAndRetryDeadlineAndDoesNotRetainCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let retry = Date(timeIntervalSince1970: 1_000_000)
        let result = LyricsFetchResult.timed(LyricTimeline(lines: [.init(start: 0, text: "A")]))
        var cache: LyricsCache? = LyricsCache(directory: directory)
        weak let owner = cache
        await cache?.put("test", result: result, retryWordTimingAfter: retry)
        let before = await cache?.memoryStats()
        XCTAssertEqual(before?.count, 1)
        XCTAssertGreaterThan(before?.bytes ?? 0, 0)
        await cache?.discardMemory()
        let after = await cache?.memoryStats()
        XCTAssertEqual(after?.count, 0)
        XCTAssertEqual(after?.bytes, 0)
        let restored = await cache?.get("test")
        XCTAssertEqual(restored?.result, result)
        XCTAssertEqual(restored?.retryWordTimingAfter, retry)
        let warm = await cache?.memoryStats()
        XCTAssertEqual(warm?.count, 1)
        cache = nil
        let deadline = ContinuousClock.now + .seconds(1)
        while owner != nil, .now < deadline { await Task.yield() }
        XCTAssertNil(owner)
    }
}

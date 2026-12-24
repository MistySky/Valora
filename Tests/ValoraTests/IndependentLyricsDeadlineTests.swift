import XCTest
import Foundation
import ReferenceCore
@testable import Valora

private struct IndependentNoncooperativeLyrics: LyricsProviding {
    func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) {
                continuation.resume(returning: .timed(LyricTimeline(lines: [
                    LyricLine(start: 0, text: "late")
                ])))
            }
        }
    }
}

@MainActor
final class IndependentLyricsDeadlineTests: XCTestCase {
    @MainActor private final class HeldLyrics: LyricsProviding {
        let entered = XCTestExpectation(description: "Provider is waiting")
        private var pending: CheckedContinuation<LyricsFetchResult, Never>?

        func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult {
            await withCheckedContinuation {
                pending = $0
                entered.fulfill()
            }
        }

        func finish() {
            pending?.resume(returning: .timed(LyricTimeline(lines: [LyricLine(start: 0, text: "late")])))
            pending = nil
        }
    }

    func testCancelledLyricsControllerReleasesBeforeProviderReturns() async {
        let suite = "valora.lyrics.release.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showLyrics": true], forKey: "referenceSettingsUI")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.title = "Track"
        model.artist = "Artist"
        model.duration = 200
        model.playing = true
        let provider = HeldLyrics()
        var controller: LyricsController? = LyricsController(model: model, provider: provider)
        weak let released = controller
        controller?.start()
        let result = await XCTWaiter.fulfillment(of: [provider.entered], timeout: 2)
        XCTAssertEqual(result, .completed)
        controller?.cancel()
        controller = nil
        await Task.yield()
        XCTAssertNil(released, "a cancelled provider must not keep the controller alive")
        provider.finish()
        await Task.yield()
        XCTAssertEqual(model.lyrics, LyricsDisplayState())
    }

    func testImmediateCancellationDoesNotRetainController() async {
        let suite = "com.wangqing.valora.independent-immediate-cancel.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showLyrics": true], forKey: "referenceSettingsUI")
        let settings = RevivalSettings(defaults: defaults)
        let model = AppModel(settings: settings)
        model.title = "Track"; model.artist = "Artist"
        model.duration = 200; model.elapsed = 1; model.playing = true
        var controller: LyricsController? = LyricsController(
            model: model, provider: IndependentNoncooperativeLyrics(), budget: 0.05)
        weak let releasedController = controller
        controller?.start()
        controller?.cancel()
        // Keep the owner alive while its already-cancelled task enters the
        // cancellation handler; then drop the owner after the race attaches.
        try? await Task.sleep(nanoseconds: 20_000_000)
        controller = nil
        try? await Task.sleep(nanoseconds: 850_000_000)
        XCTAssertNil(releasedController,
                     "cancel before deadline continuation attaches must not strand the controller")
    }

    func testDeadlineSettlesWithoutWaitingForNoncooperativeProvider() async {
        let suite = "com.wangqing.valora.independent-deadline.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showLyrics": true], forKey: "referenceSettingsUI")
        let settings = RevivalSettings(defaults: defaults)
        let model = AppModel(settings: settings)
        model.title = "Track"; model.artist = "Artist"
        model.duration = 200; model.elapsed = 1; model.playing = true
        let controller = LyricsController(model: model,
                                         provider: IndependentNoncooperativeLyrics(),
                                         budget: 0.05)
        controller.start()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(model.lyrics.status, .unavailable,
                       "deadline must settle even when a provider ignores cancellation")
        XCTAssertFalse(model.showsCompactLyrics)
        try? await Task.sleep(nanoseconds: 550_000_000)
        XCTAssertEqual(model.lyrics.status, .unavailable)
        controller.cancel()
    }
}

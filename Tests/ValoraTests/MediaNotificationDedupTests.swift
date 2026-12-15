import AppKit
import Combine
import XCTest
import ReferenceCore
@testable import Valora

@MainActor
final class MediaNotificationDedupTests: XCTestCase {
    private func snapshot(elapsed: Double = 12, playing: Bool = true,
                          title: String = "Track", revision: String = "one",
                          prohibitsSkip: Bool = false) -> SystemMediaSnapshot {
        SystemMediaSnapshot([
            "bundleIdentifier": "com.test.player", "title": title,
            "artist": "Artist", "album": "Album", "durationMicros": 200_000_000,
            "elapsedTimeMicros": elapsed * 1_000_000, "playing": playing,
            "playbackRate": 1.0, "contentItemIdentifier": revision,
            "prohibitsSkip": prohibitsSkip
        ])!
    }

    private func withController(showLyrics: Bool? = nil, _ body: (AppModel, MediaController, PushSystem) -> Void) {
        let suite = "com.wangqing.valora.media-dedup.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "enableNowPlaying")
        if let showLyrics { defaults.set(["showLyrics": showLyrics], forKey: "referenceSettingsUI") }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        let source = PushSystem()
        source.initial = snapshot()
        let controller = MediaController(model, system: source, tickScheduler: ManualMediaScheduler())
        controller.start()
        defer {
            controller.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        withExtendedLifetime(model) { body(model, controller, source) }
    }

    func testProgressOnlySnapshotDoesNotRepublishMetadataButKeepsFreshAnchorAndRouting() {
        withController { model, _, source in
            var publications = 0
            let token = Publishers.MergeMany(
                model.$title.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.$artist.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.$album.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.$playing.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.$playbackRate.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.$duration.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.playbackSource.$name.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.playbackSource.$bundleIdentifier.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.playbackSource.$revisionIdentity.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.playbackSource.$canSeek.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.playbackSource.$canSkip.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.playbackSource.$canControl.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                model.playbackSource.$error.dropFirst().map { _ in () }.eraseToAnyPublisher()
            ).sink { publications += 1 }
            var anchors = 0
            let progress = model.progress.$snapshot.dropFirst().sink { _ in anchors += 1 }
            let routes = TrackChangeSpy()
            model.trackChangeReceiver = routes
            source.push(snapshot(elapsed: 48))
            XCTAssertEqual(publications, 0)
            XCTAssertEqual(anchors, 1)
            XCTAssertEqual(model.elapsed, 48, accuracy: 0.01)
            XCTAssertEqual(routes.received.count, 1, "preserve multi-display/peek routing even on a progress event")
            token.cancel(); progress.cancel()
        }
    }

    func testProgressThroughPresenterKeepsPeekBookkeepingLocalWithAndWithoutLyrics() {
        for showLyrics in [false, true] {
            withController(showLyrics: showLyrics) { model, _, source in
                let generation = model.songPeek.generation
                var global = 0
                let token = model.objectWillChange.sink { global += 1 }
                defer { token.cancel() }
                // Leave the real presenter connected. Replacing the route with
                // a counting closure would miss a hidden peek's cancellation.
                source.push(snapshot(elapsed: 48))
                XCTAssertEqual(model.elapsed, 48, accuracy: 0.01)
                XCTAssertFalse(model.songPeek.visible)
                if showLyrics { XCTAssertNotEqual(model.songPeek.generation, generation) }
                XCTAssertEqual(global, 0, "showLyrics = \(showLyrics)")
            }
        }
    }

    func testPeekPublishesOnlyVisibilityAndRejectsPreviousExpiry() {
        withController(showLyrics: false) { model, _, _ in
            model.settings.forceSimulatedNotch = true
            var global = 0
            let token = model.objectWillChange.sink { global += 1 }
            defer { token.cancel() }
            model.presenter.trackChanged(identity: "second")
            XCTAssertTrue(model.songPeek.visible)
            XCTAssertEqual(global, 1)
            let old = model.songPeek.generation
            model.presenter.trackChanged(identity: "third")
            XCTAssertEqual(model.songPeek.identity, "third")
            XCTAssertNotEqual(model.songPeek.generation, old)
            model.songPeek.expire(generation: old)
            XCTAssertTrue(model.songPeek.visible)
            XCTAssertEqual(global, 1)
            let current = model.songPeek.generation
            model.songPeek.expire(generation: current)
            XCTAssertFalse(model.songPeek.visible)
            XCTAssertEqual(global, 2)
            model.presenter.cancelPeek(reset: true)
            XCTAssertNil(model.songPeek.identity)
            XCTAssertEqual(global, 2)
        }
    }

    func testArtworkPublishesImageIdentityAndPaletteTogether() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: 2, height: 2))
        withController { model, _, _ in
            var global = 0
            let token = model.objectWillChange.sink { global += 1 }
            defer { token.cancel() }
            model.artwork = image
            XCTAssertEqual(global, 1)
            XCTAssertTrue(model.artwork === image)
            XCTAssertFalse(model.artworkIdentity.isEmpty)
            XCTAssertFalse(model.artworkColors.isEmpty)
            model.artwork = nil
            XCTAssertEqual(global, 2)
            XCTAssertTrue(model.artworkIdentity.isEmpty)
            XCTAssertTrue(model.artworkColors.isEmpty)
            model.artwork = nil
            XCTAssertEqual(global, 2)
        }
    }

    func testRepeatedEmptySourcePreservesResetAndProgressWithoutGlobalUpdates() {
        withController { model, _, source in
            source.push(nil)
            XCTAssertFalse(model.hasTrack)
            XCTAssertFalse(model.mediaIdle.visible)
            XCTAssertFalse(model.playbackSource.canSeek || model.playbackSource.canSkip || model.playbackSource.canControl)
            let generation = model.songPeek.generation
            let old = Date(timeIntervalSince1970: 1)
            model.setElapsed(0, sampledAt: old)
            var global = 0
            let token = model.objectWillChange.sink { global += 1 }
            defer { token.cancel() }
            source.push(nil)
            XCTAssertEqual(global, 0)
            XCTAssertNotEqual(model.songPeek.generation, generation)
            XCTAssertGreaterThan(model.elapsedSampleDate, old)
            XCTAssertEqual(model.elapsed, 0)
            var errors: [String?] = []
            let diagnostics = model.playbackSource.$error.dropFirst().sink { errors.append($0) }
            defer { diagnostics.cancel() }
            source.fail("disconnected")
            XCTAssertEqual(model.playbackSource.error, "disconnected")
            XCTAssertEqual(errors, ["disconnected"])
            XCTAssertEqual(global, 0)
        }
    }

    func testSourceCorrectsOptimisticModelEvenWhenItsPreviousSnapshotWasIdentical() {
        withController { model, controller, source in
            controller.command(.playPause)
            XCTAssertFalse(model.playing)
            source.push(snapshot())
            XCTAssertTrue(model.playing, "compare against live model, not only the previous source snapshot")
            XCTAssertEqual(model.playbackRate, 1)
        }
    }

    func testRealMetadataCapabilitiesRevisionAndPauseStillPublishImmediately() {
        withController { model, _, source in
            var titles: [String] = []
            let token = model.$title.dropFirst().sink { titles.append($0) }
            source.push(snapshot(elapsed: 7, playing: false, title: "Next", revision: "two", prohibitsSkip: true))
            XCTAssertEqual(titles, ["Next"])
            XCTAssertEqual(model.title, "Next")
            XCTAssertFalse(model.playing)
            XCTAssertEqual(model.playbackRate, 0)
            XCTAssertFalse(model.playbackSource.canSkip)
            XCTAssertEqual(model.playbackSource.revisionIdentity, "com.test.player\u{0}two")
            XCTAssertEqual(model.elapsed, 7, accuracy: 0.01)
            token.cancel()
        }
    }

    func testTrackingAreaIsReusedUntilGeometryChangesAndRecoversAfterExternalRemoval() {
        let suite = "com.wangqing.valora.tracking-dedup.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RevivalSettings(defaults: defaults)
        let model = AppModel(settings: settings)
        let host = EdgeHostingView(rootView: NotchView(model: model, settings: settings))
        host.frame = CGRect(x: 0, y: 0, width: 624, height: 320)
        host.trackingSize = CGSize(width: 180, height: 32)
        host.updateTrackingAreas()
        let first = host.trackingAreas.first { $0.owner === host && $0.rect.width == 180 }
        XCTAssertNotNil(first)
        host.updateTrackingAreas()
        XCTAssertTrue(host.trackingAreas.contains { $0 === first })
        host.trackingSize = CGSize(width: 240, height: 64)
        host.updateTrackingAreas()
        XCTAssertFalse(host.trackingAreas.contains { $0 === first })
        let second = host.trackingAreas.first { $0.owner === host && $0.rect.width == 240 }
        XCTAssertNotNil(second)
        if let second { host.removeTrackingArea(second) }
        host.updateTrackingAreas()
        XCTAssertTrue(host.trackingAreas.contains { $0.owner === host && $0.rect.width == 240 })
        host.trackingSize = .zero
        host.updateTrackingAreas()
        XCTAssertFalse(host.trackingAreas.contains { $0.owner === host && $0.rect.width == 240 })
    }
}

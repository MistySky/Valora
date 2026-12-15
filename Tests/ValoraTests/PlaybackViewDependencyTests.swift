import AppKit
import Combine
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class PlaybackViewDependencyTests: XCTestCase {
    private enum Surface {
        case notch, player, progress, lyrics, lock
    }

    private func makeModel() throws -> AppModel {
        let suite = "valora.playback-views." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.title = "Demo"
        model.duration = 180
        model.playing = true
        return model
    }

    /// Subscribe before the edit, exactly as a mounted view does. Delivery
    /// must be synchronous so the current animation transaction still exists.
    private func expect(_ expected: Set<Surface>, in model: AppModel, line: UInt = #line,
                        edit: () -> Void) {
        let channels: [Surface: PlaybackViewUpdates] = [
            .notch: model.notchUpdates, .player: model.playerUpdates,
            .progress: model.progressUpdates, .lyrics: model.lyricsUpdates,
            .lock: model.settings.lockCardUpdates
        ]
        var fired = Set<Surface>()
        var tokens = Set<AnyCancellable>()
        for (surface, channel) in channels {
            channel.objectWillChange.sink { fired.insert(surface) }.store(in: &tokens)
        }
        XCTAssertTrue(fired.isEmpty, line: line)
        withExtendedLifetime(tokens) {
            edit()
            XCTAssertEqual(fired, expected, line: line)
        }
    }

    func testBackgroundAndTransportOnlyEventsLeaveUnrelatedViewsAlone() throws {
        let model = try makeModel()
        expect([], in: model) {
            model.playbackSource.frontmostBundleIdentifier = "fixture"
            model.connection.outputName = "Fixture"
            model.playbackSource.error = "error"
            model.playbackSource.name = "Other"
            model.lockScreen.musicCardVisible = true
            model.settings.hoverDelay = 0.5
            model.elapsed = 20
            model.output.volume = 0.2
        }
        XCTAssertEqual(model.progress.elapsed, 20)
        expect([.notch], in: model) { model.isPointerInside = true }
        expect([.lyrics], in: model) { model.playbackRate = 1.5 }
        expect([.player], in: model) { model.playbackSource.canSkip = true }
        expect([.progress], in: model) { model.playbackSource.canSeek = true }
        expect([.progress], in: model) { model.settings.showRemainingTime.toggle() }
        expect([.progress, .lyrics], in: model) { model.duration = 210 }
        expect([.player, .lyrics], in: model) { model.album = "Live" }
        expect([.notch, .player], in: model) { model.playbackSource.revisionIdentity = "new" }
        expect([.notch, .player, .lyrics], in: model) { model.playing = false }
        expect([.notch, .player, .progress, .lyrics], in: model) { model.title = "Next" }
    }

    func testPreferenceChangesAreIndependentOnDesktopAndLockScreen() throws {
        let model = try makeModel()
        @MainActor func set(_ desktop: Bool, _ lock: Bool, _ style: String = "Monochrome") {
            model.settings.defaults.set(["showLyrics": desktop, "lockScreenLyrics": lock,
                                         "progressStyle": style], forKey: "referenceSettingsUI")
            model.settings.reloadPreferences()
        }
        expect([.notch], in: model) { set(true, false) }
        expect([.lock], in: model) { set(true, true) }
        expect([.progress], in: model) { set(true, true, "Gradient") }
        expect([.notch, .lock], in: model) { set(false, false, "Gradient") }
        expect([.lock], in: model) {
            model.settings.defaults.set([LockGlassIntensity.key: 0.8, "progressStyle": "Gradient"],
                                        forKey: "referenceSettingsUI")
            model.settings.reloadPreferences()
        }
    }

    func testGeometryOnlyChangesAtLyricAvailabilityEdges() throws {
        let model = try makeModel()
        func line(_ text: String) -> LyricsDisplayState {
            LyricsDisplayState(status: .ready, timeline: .init(lines: [.init(start: 0, text: text)]))
        }
        expect([.lyrics], in: model) { model.lyrics = .init(status: .loading) }
        expect([.notch, .lyrics], in: model) { model.lyrics = line("第一行") }
        let revision = model.lyricsRevision
        expect([.lyrics], in: model) { model.lyrics = line("第二行") }
        XCTAssertGreaterThan(model.lyricsRevision, revision)
        expect([.notch, .lyrics], in: model) { model.lyrics = .init(status: .noLyrics) }
        expect([.notch, .lyrics], in: model) { model.notchSurfaceOnScreen = false }
    }

    func testNotchKeepsPresentationLockAndPeekVisibilityEdges() throws {
        let model = try makeModel()
        expect([], in: model) { model.songPeek.observe(identity: "first", eligible: true) }
        expect([.notch], in: model) { model.songPeek.observe(identity: "next", eligible: true) }
        expect([], in: model) { model.songPeek.observe(identity: "again", eligible: true) }
        expect([.notch], in: model) { model.songPeek.cancel() }
        expect([.notch], in: model) { model.presentation.begin(expanding: true) }
        expect([.notch], in: model) { model.expandedShowsMonitor = true }
        expect([.notch], in: model) { model.lockScreen.indicator.beginLocking() }
        expect([.notch], in: model) { model.lockScreen.indicator.beginNeutralizing() }
        expect([.notch], in: model) { model.lockScreen.overlayReady = true }
        expect([.notch], in: model) { model.connection.arrivalGeneration += 1 }
    }

    func testSharedSubscriptionRelaysBeforeAssignmentAndReconnectsAfterUnmount() throws {
        let model = try makeModel()
        var first: [Bool] = [], second: [Bool] = []
        let a = model.playerUpdates.objectWillChange.sink { first.append(model.playing) }
        let b = model.playerUpdates.objectWillChange.sink { second.append(model.playing) }
        withAnimation(.easeOut(duration: 0.12)) { model.playing = false }
        XCTAssertEqual(first, [true])
        XCTAssertEqual(second, [true])
        a.cancel()
        model.playing = true
        XCTAssertEqual(first, [true])
        XCTAssertEqual(second, [true, false])
        b.cancel()
        model.playing = false
        let c = model.playerUpdates.objectWillChange.sink { first.append(model.playing) }
        defer { c.cancel() }
        XCTAssertEqual(first, [true])
        model.playing = true
        XCTAssertEqual(first, [true, false])
    }

    private struct TransactionProbe: View {
        let model: AppModel
        @ObservedObject var updates: PlaybackViewUpdates
        let record: (Animation?) -> Void
        var body: some View {
            Color.clear.frame(width: model.isPointerInside ? 120 : 100, height: 30)
                .transaction { record($0.animation) }
        }
    }

    func testMountedObserverReceivesTheOriginatingAnimation() throws {
        let model = try makeModel()
        var animations: [Animation?] = []
        let probe = TransactionProbe(model: model, updates: model.notchUpdates) { animations.append($0) }
        let host = NSHostingView(rootView: probe)
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 30)
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(host.window)
        XCTAssertEqual(host.fittingSize.width, 100)
        animations.removeAll()
        let spring = Animation.spring(duration: NotchHoverMetrics.duration,
                                      bounce: NotchHoverMetrics.bounce(entering: true))
        withAnimation(spring) { model.isPointerInside = true }
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
        XCTAssertTrue(animations.contains(spring))
    }

    func testCoverReplacementAndRemovalReachArtworkWaveformProgressAndLyrics() throws {
        let model = try makeModel()
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for color in [NSColor.red, NSColor.blue] {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
            let image = NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: 2, height: 2))
            expect([.notch, .player, .progress, .lyrics], in: model) { model.artwork = image }
            XCTAssertTrue(model.artwork === image)
        }
        expect([.notch, .player, .progress, .lyrics], in: model) { model.artwork = nil }
        expect([], in: model) { model.artwork = nil }
    }

    func testObservingAllSurfacesDoesNotOwnTheAppOrSettings() throws {
        var model: AppModel? = try makeModel()
        weak let app = model
        weak let preferences = model?.settings
        let updates = [model!.notchUpdates, model!.playerUpdates, model!.progressUpdates,
                       model!.lyricsUpdates, model!.settings.lockCardUpdates]
        let tokens = updates.map { $0.objectWillChange.sink {} }
        withExtendedLifetime(tokens) {
            model = nil
            XCTAssertNil(app)
            XCTAssertNil(preferences)
        }
    }

    func testOffscreenNotchRespondsToLiveGeometryWithoutRemounting() throws {
        let model = try makeModel()
        let host = NSHostingView(rootView: NotchView(model: model, settings: model.settings))
        host.frame = CGRect(x: 0, y: 0, width: 624, height: 320)
        @MainActor func size() -> CGSize {
            host.layoutSubtreeIfNeeded()
            XCTAssertNil(host.window)
            return host.fittingSize
        }
        let compact = size()
        let token = try XCTUnwrap(model.presentation.begin(expanding: true))
        model.presentation.complete(generation: token)
        let expanded = size()
        XCTAssertGreaterThan(expanded.height, compact.height)
        model.showsOutputVolume = true
        XCTAssertEqual(size().height, expanded.height + 32)
        model.playbackSource.error = "unrelated"
        XCTAssertEqual(size().height, expanded.height + 32)
        model.showsOutputVolume = false
        XCTAssertEqual(size(), expanded)
        let collapse = try XCTUnwrap(model.presentation.begin(expanding: false))
        model.presentation.complete(generation: collapse)
        XCTAssertEqual(size(), compact)
    }
}

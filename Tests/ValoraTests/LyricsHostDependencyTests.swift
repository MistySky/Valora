#if VALORA_LYRICS_EXPERIMENT
import AppKit
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class LyricsHostDependencyTests: XCTestCase {
    private func makeModel() throws -> AppModel {
        let suite = "valora.lyric-host." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.title = "Song"
        model.duration = 180
        return model
    }

    #if DEBUG
    func testAutomaticOwnerIsCreatedAtMountUsingTheCurrentTrack() throws {
        let model = try makeModel()
        var hosts: [LyricsRowExperimentHost] = []
        let previous = LyricsRowExperimentDebug.onAutomaticHostCreated
        LyricsRowExperimentDebug.onAutomaticHostCreated = { hosts.append($0) }
        defer { LyricsRowExperimentDebug.onAutomaticHostCreated = previous }

        let row = ExperimentalDesktopLyricsView(model: model, width: 180)
        XCTAssertTrue(hosts.isEmpty)
        model.title = "Updated before mounting"
        let view = NSHostingView(rootView: row)
        view.frame = NSRect(x: 0, y: 0, width: 240, height: 32)
        view.layoutSubtreeIfNeeded()
        _ = view.fittingSize
        XCTAssertNil(view.window)
        XCTAssertEqual(hosts.count, 1)
        let host = try XCTUnwrap(hosts.first)
        XCTAssertTrue(host.isActiveOwner)
        XCTAssertEqual(host.identity, model.lyricsPresentationIdentity)
        XCTAssertEqual(host.transitionStrategy, .build26SwiftUI)
        XCTAssertEqual(host.textPreparer.windowCreations, 0)
    }

    func testDesktopRowKeepsOneOwnerWhenWidthChanges() throws {
        let model = try makeModel()
        var hosts: [LyricsRowExperimentHost] = []
        let previous = LyricsRowExperimentDebug.onAutomaticHostCreated
        LyricsRowExperimentDebug.onAutomaticHostCreated = { hosts.append($0) }
        defer { LyricsRowExperimentDebug.onAutomaticHostCreated = previous }

        let view = NSHostingView(rootView: DesktopLyricsRow(model: model, width: 180))
        view.frame = NSRect(x: 0, y: 0, width: 280, height: 32)
        view.layoutSubtreeIfNeeded()
        let firstSize = view.fittingSize
        let owner = try XCTUnwrap(hosts.first)
        let generation = owner.generation
        view.rootView = DesktopLyricsRow(model: model, width: 200)
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(view.fittingSize.width, firstSize.width)
        XCTAssertNil(view.window)
        XCTAssertEqual(hosts.count, 1)
        XCTAssertEqual(owner.generation, generation)
        XCTAssertEqual(owner.textPreparer.windowCreations, 0)
    }
    #endif

    func testExplicitOwnerIsPreparedImmediatelyAndKeepsItsExistingLease() throws {
        let model = try makeModel()
        let host = LyricsRowExperimentHost()
        defer { host.invalidate() }
        _ = ExperimentalDesktopLyricsView(model: model, width: 180, active: true,
                                          transitionStrategy: .legacyTimer, host: host)
        XCTAssertTrue(host.isActiveOwner)
        XCTAssertEqual(host.transitionStrategy, .legacyTimer)
        XCTAssertEqual(host.identity, model.lyricsPresentationIdentity)
        let identity = host.identity
        let generation = host.generation
        let first = LyricLine(start: 0, text: "Line")
        host.reportLine(first, outgoing: nil, generation: generation, identity: identity)
        model.title = "Next"
        _ = ExperimentalDesktopLyricsView(model: model, width: 200, active: true,
                                          transitionStrategy: .legacyTimer, host: host)
        XCTAssertEqual(host.identity, identity)
        XCTAssertEqual(host.generation, generation)
        XCTAssertEqual(host.displayedLine, first)
        XCTAssertNotEqual(host.identity, model.lyricsPresentationIdentity)
        XCTAssertEqual(host.textPreparer.windowCreations, 0)
    }
}
#endif

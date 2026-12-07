import XCTest
import AppKit
@testable import Valora
import ReferenceCore

private actor CountingInlineLyricsProvider: LyricsProviding {
    private(set) var count = 0
    func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult {
        count += 1
        return .timed(LyricTimeline(lines: [LyricLine(start: 0, text: "同一份歌词")]))
    }
}

/// Model/policy tests only: no windows, hardware actions or live media reads.
@MainActor
final class MusicDisplayPolicyTests: XCTestCase {
    private func display(_ id: String, builtIn: Bool = false, active: Bool = true,
                         origin: CGPoint = .zero) -> DisplayDescriptor {
        DisplayDescriptor(id: id, name: id,
                          frame: CGRect(origin: origin, size: CGSize(width: 1728, height: 1117)),
                          safeAreaTop: builtIn ? 32 : 0,
                          auxiliaryLeftWidth: builtIn ? 771.5 : nil,
                          auxiliaryRightWidth: builtIn ? 771.5 : nil,
                          menuBarHeight: 32, isBuiltIn: builtIn, isActive: active)
    }

    func testLockDisplayMenuAndResolverUseDistinctKeysForSameNamedDisplays() {
        let main = display("internal", builtIn: true)
        func external(_ id: String, active: Bool = true) -> DisplayDescriptor {
            DisplayDescriptor(id: id, name: "Studio Display", frame: .zero, safeAreaTop: 0,
                auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24, isActive: active)
        }
        let left = external("left"), right = external("right")
        let displays = [left, main, right, external("offline", active: false)]
        let menu = SettingsDisplayCatalog.menuChoices(for: displays)
        XCTAssertEqual(menu.map(\.key), ["Built-in display", "display:left", "display:right"])
        let keys = menu.filter { $0.title.hasPrefix("Studio Display") }
        XCTAssertEqual(keys.map(\.title), ["Studio Display (1)", "Studio Display (2)"])
        XCTAssertEqual(keys.count, 2)
        let saved = LockDisplayPolicy.selectionKey(for: right)
        let reconnected = SettingsDisplayCatalog.menuChoices(for: [right])
        XCTAssertEqual(reconnected.last?.key, saved)
        XCTAssertEqual(reconnected.last?.title, "Studio Display")
        XCTAssertEqual(LockDisplayPolicy.select(from: displays, preference: keys.last?.key ?? "")?.id, right.id)
        XCTAssertEqual(LockDisplayPolicy.select(from: displays, preference: LockDisplayPolicy.mainDisplay)?.id, left.id)
        XCTAssertEqual(LockDisplayPolicy.select(from: displays)?.id, main.id)
        XCTAssertEqual(LockDisplayPolicy.select(from: [left, main], preference: LockDisplayPolicy.selectionKey(for: right))?.id, main.id)
    }

    private func withDisplayPreferences(_ values: [String: String] = [:], _ body: (UserDefaults) -> Void) {
        let suite = "valora.display-selection.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(values, forKey: "referenceSettingsUI")
        body(defaults)
    }

    func testDisconnectFallsBackAndReconnectRestoresPreferredExternalAfterOfflineRelaunch() {
        let builtIn = display("internal", builtIn: true)
        let preferred = display("U2701B")
        let other = display("other")
        let preference = SettingsDisplayCatalog.key(for: preferred)
        withDisplayPreferences(["showOnDisplay": preference]) { defaults in
            @MainActor
            func check(_ draft: SettingsDraft, screens: [DisplayDescriptor], target: DisplayDescriptor?,
                       line: UInt = #line) {
                draft.reconcileDisplaySelection(in: screens)
                let stored = RevivalSettings(defaults: defaults)
                XCTAssertEqual(stored.selectedDisplay, preference, line: line)
                XCTAssertEqual(SettingsDisplayCatalog.target(stored.selectedDisplay, in: screens), target, line: line)
                XCTAssertEqual(LockDisplayPolicy.targets(from: screens, preference: stored.lockPreferences.display),
                               target.map { [$0] } ?? [], line: line)
            }

            let draft = SettingsDraft(defaults: defaults)
            check(draft, screens: [builtIn, preferred], target: preferred)
            check(draft, screens: [], target: nil)
            check(draft, screens: [other, builtIn], target: builtIn)
            let relaunched = SettingsDraft(defaults: defaults)
            check(relaunched, screens: [other, builtIn], target: builtIn)
            check(relaunched, screens: [other], target: other)
            check(relaunched, screens: [other, builtIn, preferred], target: preferred)
        }
    }

    func testExplicitSelectionDuringFallbackWinsWhenOriginalScreenReturns() {
        let builtIn = display("internal", builtIn: true)
        let original = display("U2701B")
        let other = display("other")
        for choice in [builtIn, other] {
            withDisplayPreferences(["showOnDisplay": SettingsDisplayCatalog.key(for: original)]) { defaults in
                let draft = SettingsDraft(defaults: defaults)
                draft.reconcileDisplaySelection(in: [other, builtIn])
                let key = SettingsDisplayCatalog.key(for: choice)
                draft.binding("showOnDisplay", "").wrappedValue = key
                let screens = [original, other, builtIn]
                draft.reconcileDisplaySelection(in: screens)
                let reopened = RevivalSettings(defaults: defaults)
                XCTAssertEqual(reopened.selectedDisplay, key)
                XCTAssertEqual(SettingsDisplayCatalog.target(reopened.selectedDisplay, in: screens), choice)
                XCTAssertEqual(LockDisplayPolicy.targets(from: screens, preference: reopened.lockPreferences.display), [choice])
            }
        }
    }

    func testOfflineLegacyDisplayNameMigratesWhenThatDisplayReturns() {
        let builtIn = display("internal", builtIn: true)
        let external = display("U2701B")
        for oldKey in ["showOnDisplay", "lockScreenDisplay"] {
            withDisplayPreferences([oldKey: external.name]) { defaults in
                SettingsDraft(defaults: defaults).reconcileDisplaySelection(in: [builtIn])
                let relaunched = SettingsDraft(defaults: defaults)
                relaunched.reconcileDisplaySelection(in: [builtIn, external])
                let expected = SettingsDisplayCatalog.key(for: external)
                let settings = RevivalSettings(defaults: defaults)
                XCTAssertEqual(settings.selectedDisplay, expected)
                XCTAssertEqual(settings.lockPreferences.display, expected)
            }
        }
    }

    func testInitialAndLegacyAutomaticDisplayChoicesStillResolveToOneScreen() {
        let builtIn = display("internal", builtIn: true)
        let external = display("U2701B")
        let choices: [String?] = [nil, "Automatic", "All displays", "Main display"]
        for choice in choices {
            let values = choice.map { ["showOnDisplay": $0] } ?? [:]
            withDisplayPreferences(values) { defaults in
                let draft = SettingsDraft(defaults: defaults)
                draft.reconcileDisplaySelection(in: [external, builtIn])
                let expected = SettingsDisplayCatalog.key(for: choice == "Main display" ? external : builtIn)
                XCTAssertEqual(RevivalSettings(defaults: defaults).selectedDisplay, expected)
            }
        }
    }

    func testLockPrefersOnlineBuiltInEvenWhenExternalIsMain() {
        XCTAssertEqual(LockDisplayPolicy.select(from: [display("external"), display("internal", builtIn: true)])?.id,
                       "internal")
    }

    func testClamshellAndDesktopUseMainExternalFallback() {
        let external = display("main", origin: CGPoint(x: -1728, y: 200))
        for all in [[external, display("internal", builtIn: true, active: false)],
                    [external, display("secondary")]] {
            XCTAssertEqual(LockDisplayPolicy.select(from: all)?.frame, external.frame)
        }
        XCTAssertNil(LockDisplayPolicy.select(from: []))
        XCTAssertNil(LockDisplayPolicy.select(from: [display("internal", builtIn: true, active: false)]))
    }

    func testOpenLidAndUnplugRecomputeOneTargetWithoutMusicSelection() {
        let main = display("external")
        let internalScreen = display("internal", builtIn: true)
        XCTAssertEqual(LockDisplayPolicy.select(from: [main, internalScreen])?.id, "internal")
        XCTAssertEqual(LockDisplayPolicy.select(from: [main])?.id, "external")
        XCTAssertEqual(LockDisplayPolicy.select(from: [internalScreen])?.id, "internal")
        XCTAssertTrue(LockDisplayPolicy.geometry(for: internalScreen).hasPhysicalNotch)
        XCTAssertFalse(LockDisplayPolicy.geometry(for: main).hasPhysicalNotch)
        XCTAssertEqual(LockDisplayPolicy.geometry(for: main).compact.height, 26.5)
    }

    func testInlineOnlyChangesCompactPositionAndPreservesExpandedLyrics() {
        let suite = "valora.display-policy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showLyrics": true, "inlineLyrics": true], forKey: "referenceSettingsUI")
        let settings = RevivalSettings(defaults: defaults)
        let model = AppModel(settings: settings)
        model.title = "Fixture"
        model.lyrics = LyricsDisplayState(status: .ready,
            timeline: LyricTimeline(lines: [LyricLine(start: 0, text: "歌词测试")]))
        model.notchGeometry = LockDisplayPolicy.geometry(for: display("external"))
        model.inlineLyricsDisplayEligible = true
        let timeline = model.lyrics.timeline
        XCTAssertTrue(model.showsInlineLyrics)
        XCTAssertFalse(model.showsCompactLyrics)
        XCTAssertEqual(model.visibleSize.height, model.notchGeometry.compact.height)
        XCTAssertTrue(model.showsLyricsInExpanded)

        model.inlineLyricsDisplayEligible = false // physical or multiple targets
        XCTAssertFalse(model.showsInlineLyrics)
        XCTAssertTrue(model.showsCompactLyrics)
        XCTAssertEqual(model.visibleSize.height, model.notchGeometry.compact.height + 32)
        XCTAssertEqual(model.lyrics.timeline, timeline)

        defaults.set(["showLyrics": true, "inlineLyrics": false], forKey: "referenceSettingsUI")
        settings.reloadPreferences()
        model.inlineLyricsDisplayEligible = true
        XCTAssertTrue(model.showsInlineLyrics)
        XCTAssertFalse(model.showsCompactLyrics)
        XCTAssertTrue(model.showsLyricsInExpanded)
    }

    func testGeneralOwnsTheSingleDisplayAndHoverControls() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/Valora/SettingsView.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private var general:"))
        let end = try XCTUnwrap(source.range(of: "private var lockScreen:"))
        let general = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(general.contains("Launch at login"))
        XCTAssertTrue(general.contains("showApplicationMenuBarIcon"))
        for key in ["forceSimulatedNotch", "showOnDisplay", "hoverEnabled"] {
            XCTAssertTrue(general.contains(key))
        }
        XCTAssertFalse(source.contains("musicDisplaySettings"))
    }

    func testLyricsSettingsHasTwoIndependentSwitches() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/Valora/SettingsView.swift"), encoding: .utf8)
        let musicStart = try XCTUnwrap(source.range(of: "@ViewBuilder private var music:"))
        let lyricsStart = try XCTUnwrap(source.range(of: "private var lyricsSettings:"))
        let aboutStart = try XCTUnwrap(source.range(of: "private var aboutPage:"))
        let music = String(source[musicStart.lowerBound..<lyricsStart.lowerBound])
        let lyrics = String(source[lyricsStart.lowerBound..<aboutStart.lowerBound])
        XCTAssertTrue(music.contains("lyricsSettings\n"))
        XCTAssertFalse(music.contains("Show lyrics"))
        XCTAssertFalse(music.contains("Inline lyrics"))
        XCTAssertTrue(lyrics.contains("toggle(\"刘海屏歌词\", \"showLyrics\")"))
        XCTAssertFalse(lyrics.contains("if draft.value(\"showLyrics\", false)"))
        XCTAssertFalse(lyrics.contains("toggle(\"Inline lyrics\", \"inlineLyrics\")"))
        XCTAssertTrue(lyrics.contains("toggle(\"Lock screen lyrics\", \"lockScreenLyrics\")"))
        XCTAssertLessThan(lyricsStart.lowerBound, aboutStart.lowerBound)
    }

    func testInlinePreferencePersistsWithoutStartingAnotherLyricsRequest() async throws {
        let suite = "valora.inline-request.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showLyrics": true], forKey: "referenceSettingsUI")
        let settings = RevivalSettings(defaults: defaults)
        let model = AppModel(settings: settings)
        model.title = "Fixture"; model.artist = "Artist"; model.duration = 200
        let provider = CountingInlineLyricsProvider()
        let controller = LyricsController(model: model, provider: provider)
        controller.start()
        defer { controller.cancel() }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(model.lyrics.status, .ready)
        let timeline = model.lyrics.timeline
        let draft = SettingsDraft(defaults: defaults)
        draft.binding("inlineLyrics", false).wrappedValue = true
        settings.reloadPreferences()
        controller.mediaMetadataChanged()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(model.lyrics.timeline, timeline)
        let count = await provider.count
        XCTAssertEqual(count, 1, "position changes must reuse the loaded timeline")
    }

    /// V0096: lock display selection stays independent, but the *shape* follows
    /// the existing force-simulated switch on screens without a real notch.
    func testLockGeometryFollowsSimulationOnlyWithoutPhysicalNotch() {
        let external = DisplayDescriptor(id: "ext", name: "External",
            frame: CGRect(x: -1920, y: 300, width: 1920, height: 1080), safeAreaTop: 0,
            auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 25)
        let builtIn = DisplayDescriptor(id: "internal", name: "Built-in",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeAreaTop: 32,
            auxiliaryLeftWidth: 771.5, auxiliaryRightWidth: 771.5, menuBarHeight: 32,
            isBuiltIn: true)

        let capsule = LockDisplayPolicy.geometry(for: external, simulated: false)
        let simulated = LockDisplayPolicy.geometry(for: external, simulated: true)
        XCTAssertFalse(capsule.hasPhysicalNotch)
        // The simulated shape differs in size/contour, not in the hardware flag.
        XCTAssertNotEqual(capsule.compact.height, simulated.compact.height,
                          "switch on must use the simulated notch shape")
        XCTAssertEqual(simulated.compact.height, 24, accuracy: 0.001)
        XCTAssertEqual(capsule.compact.height, 19.5, accuracy: 0.001)

        // A real notch keeps hardware geometry even with the switch on.
        let hardware = LockDisplayPolicy.geometry(for: builtIn, simulated: true)
        XCTAssertTrue(hardware.hasPhysicalNotch)
        XCTAssertEqual(hardware.compact.height, LockDisplayPolicy.geometry(for: builtIn).compact.height)
    }
}

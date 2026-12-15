import Combine
import Foundation
import XCTest
@testable import Valora

@MainActor
final class SettingsArchitectureTests: XCTestCase {
    private let suite = "valora.settings.architecture." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    func testReloadingTheSliderNeverWritesRootPreferences() {
        let runtime = RevivalSettings(defaults: defaults)
        let draft = SettingsDraft(defaults: defaults)
        draft.binding("hoverDelay", 0.0).wrappedValue = 0.4
        XCTAssertEqual(runtime.hoverDelay, 0.4)
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted(), ["referenceSettingsUI"])
        defaults.set(0.25, forKey: "hoverDelay")
        runtime.hoverEnabled = true
        XCTAssertEqual(defaults.double(forKey: "hoverDelay"), 0.25)
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted(),
                       ["hoverDelay", "hoverEnabled", "referenceSettingsUI"])
        let restored = RevivalSettings(defaults: defaults)
        XCTAssertTrue(restored.hoverEnabled)
        XCTAssertEqual(restored.hoverDelay, runtime.hoverDelay)
    }

    func testStaleEditorsMergeOnlyTheirKeysAndPreserveUnknownValues() {
        defaults.set(["future": ["a", "b"]], forKey: "referenceSettingsUI")
        let first = SettingsDraft(defaults: defaults)
        let second = SettingsDraft(defaults: UserDefaults(suiteName: suite)!)
        let runtime = RevivalSettings(defaults: defaults)
        first.binding("showLyrics", false).wrappedValue = true
        second.binding("progressStyle", "Monochrome").wrappedValue = "Colored"
        first.lockGlassIntensity.wrappedValue = 0.8
        let stored = SettingsDraft.storedValues(in: defaults)
        XCTAssertEqual(stored["future"] as? [String], ["a", "b"])
        XCTAssertEqual(stored["showLyrics"] as? Bool, true)
        XCTAssertEqual(first.value("progressStyle", ""), "Colored")
        XCTAssertEqual(runtime.lockGlassIntensity, 0.8)
        let restored = RevivalSettings(defaults: defaults)
        XCTAssertEqual(runtime.musicPreferences, restored.musicPreferences)
        XCTAssertEqual(runtime.lockGlassIntensity, restored.lockGlassIntensity)
    }

    func testOnlyTheAffectedMenuReceivesChangesAndRevocationIsSynchronous() async {
        let draft = SettingsDraft(defaults: defaults)
        let otherEditor = SettingsDraft(defaults: defaults)
        let isolatedSuite = suite + ".isolated"
        let isolated = UserDefaults(suiteName: isolatedSuite)!
        defer { isolated.removePersistentDomain(forName: isolatedSuite) }
        var calendar: [Bool] = []
        var visibility: [SettingsDraft.MenuVisibility] = []
        let token = draft.observeMenuChanges(refreshHolidays: {
            calendar.append(draft.value("enableCalendar", false))
        }, updateVisibility: { visibility.append($0) })
        defer { token.cancel() }
        draft.binding("hoverDelay", 0.0).wrappedValue = 0.6
        draft.binding("showLyrics", false).wrappedValue = true
        draft.lockGlassIntensity.wrappedValue = 0.7
        SettingsDraft(defaults: isolated).binding("enableCalendar", false).wrappedValue = true
        SettingsDraft(defaults: isolated).binding("enableSystemMonitor", true).wrappedValue = false
        draft.binding("enableCalendar", false).wrappedValue = true
        otherEditor.binding("enableCalendar", false).wrappedValue = false
        XCTAssertEqual(calendar, [true, false])
        draft.binding("enableSystemMonitor", true).wrappedValue = false
        draft.binding("enableSystemMonitor", true).wrappedValue = false
        otherEditor.binding("showApplicationMenuBarIcon", true).wrappedValue = false
        XCTAssertTrue(visibility.isEmpty)
        await nextMainTurn()
        XCTAssertEqual(visibility, [.monitor, .application])
        XCTAssertFalse(draft.value("showApplicationMenuBarIcon", true))
        XCTAssertEqual(calendar, [true, false])
    }

    func testDuplicateEditIsSilentAndQueuedChangesRetireWithSubscription() async {
        let draft = SettingsDraft(defaults: defaults)
        var deliveries = 0
        var changes = 0
        let token = draft.observeMenuChanges(refreshHolidays: { XCTFail() },
                                             updateVisibility: { _ in deliveries += 1 })
        let observation = draft.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        let toggle = draft.binding("enableSystemMonitor", true)
        toggle.wrappedValue = false
        toggle.wrappedValue = false
        XCTAssertEqual(changes, 1)
        token.cancel()
        await nextMainTurn()
        XCTAssertEqual(deliveries, 0)
    }

    private func nextMainTurn() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
}

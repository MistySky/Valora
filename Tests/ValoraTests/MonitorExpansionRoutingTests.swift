import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class MonitorExpansionRoutingTests: XCTestCase {
    private func withModel(_ values: [String: Bool] = [:], _ body: (AppModel) -> Void) {
        let suite = "valora.monitor-routing.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(values, forKey: "referenceSettingsUI")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.settings.bluetoothEnabled = true
        model.settings.nowPlayingEnabled = true
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0,
            auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24, simulated: false)
        body(model)
        model.presenter.resetForScreenChange()
    }

    private let device = AudioDevice(id: "fixture", name: "AirPods", left: 84, right: 83,
                                     single: nil, active: true, isAirPods: true)

    func testMusicOpensMonitorOnceAndReopeningTheNotchRestoresMusic() {
        withModel { model in
            model.title = "Synthetic track"
            model.playing = true
            model.presenter.mediaStateChanged()
            model.connection.devices = [device]
            model.presenter.expandOnHover()
            XCTAssertTrue(model.expanded)
            XCTAssertFalse(model.expandedShowsMonitor)
            let generation = model.presentation.generation
            model.presenter.openExpandedMonitor()
            XCTAssertTrue(model.expandedShowsMonitor)
            model.presenter.expandOnHover()
            model.presenter.expand()
            XCTAssertTrue(model.expandedShowsMonitor)
            model.presenter.openExpandedMonitor()
            XCTAssertTrue(model.expandedShowsMonitor)
            XCTAssertEqual(model.presentation.generation, generation)
            model.presenter.collapse()
            model.presenter.expand()
            XCTAssertTrue(model.expanded)
            XCTAssertFalse(model.expandedShowsMonitor, "Reopening starts on music even during the previous collapse")
        }
    }

    func testHoverWithoutReadingsStaysCompactAndClickOpensIdlePlayer() {
        withModel { model in
            model.presenter.expandOnHover()
            XCTAssertFalse(model.expanded)
            model.presenter.expand()
            XCTAssertTrue(model.expanded)
            XCTAssertFalse(model.expandedShowsMonitor)
        }
    }

    func testPhysicalNotchCanSwitchToMonitorWithoutShowingCompactReadings() {
        // A device with previously disabled location switches still appears in the expanded notch.
        withModel(["deviceBatteryIdle": false, "deviceBatteryPanel": false]) { model in
            model.notchGeometry = .calculate(screenWidth: 1728, safeAreaTop: 32,
                auxiliaryLeftWidth: 771.5, auxiliaryRightWidth: 771.5, menuBarHeight: 32, simulated: false)
            model.connection.devices = [device]
            XCTAssertFalse(model.eligibleForIdleStatus)
            model.presenter.expandOnHover()
            XCTAssertTrue(model.expanded)
            XCTAssertFalse(model.expandedShowsMonitor)
            model.presenter.openExpandedMonitor()
            XCTAssertTrue(model.expandedShowsMonitor)
            let generation = model.presentation.generation
            model.settings.bluetoothEnabled = false
            model.presenter.reconcileExpandedPage()
            XCTAssertFalse(model.expandedShowsMonitor)
            XCTAssertTrue(model.expanded)
            XCTAssertEqual(model.presentation.generation, generation)
        }
    }

    func testMusicOffOpensMonitorDirectlyAndClosesOnlyWhenLastSourceDisappears() {
        withModel { model in
            model.settings.nowPlayingEnabled = false
            model.connection.devices = [device]
            model.presenter.expand()
            XCTAssertTrue(model.expandedShowsMonitor)
            model.presenter.openExpandedMonitor()
            XCTAssertTrue(model.expandedShowsMonitor)
            model.connection.devices = []
            model.presenter.reconcileExpandedPage()
            XCTAssertFalse(model.expanded)
            model.connection.devices = [device]
            model.presenter.expandOnHover()
            XCTAssertTrue(model.expanded)
            XCTAssertTrue(model.expandedShowsMonitor)
        }
    }

    func testFirstQuotaReadCanOpenPhysicalMonitorWithMusicOff() {
        withModel(["enableCodexUsage": true]) { model in
            model.notchGeometry = .calculate(screenWidth: 1728, safeAreaTop: 32,
                auxiliaryLeftWidth: 771.5, auxiliaryRightWidth: 771.5, menuBarHeight: 32, simulated: false)
            model.settings.nowPlayingEnabled = false
            model.codexUsage = CodexUsageProvider(readLimits: { throw CodexUsageError.missingEngine })
            XCTAssertFalse(model.hasExpandedMonitorContent)
            model.presenter.expandOnHover()
            XCTAssertTrue(model.expanded)
            XCTAssertTrue(model.expandedShowsMonitor)
            model.presenter.reconcileExpandedPage()
            XCTAssertTrue(model.expanded, "An initial snapshot may be waiting for on-demand activation")
            model.settings.defaults.set(["enableCodexUsage": false], forKey: "referenceSettingsUI")
            model.settings.reloadPreferences()
            model.presenter.reconcileExpandedPage()
            XCTAssertFalse(model.expanded)
        }
    }
}

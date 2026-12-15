import Combine
import XCTest
@testable import Valora

@MainActor
final class PowerShutdownTests: XCTestCase {
    func testDisablingQuotaWhileAsleepDoesNotInventAnAwakeReading() throws {
        let suite = "valora.sleep-demand." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(false, forKey: "enableNowPlaying")
        prefs.set(["enableCodexUsage": true], forKey: "referenceSettingsUI")
        let model = AppModel(settings: RevivalSettings(defaults: prefs))
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
            auxiliaryRightWidth: nil, menuBarHeight: 24, simulated: false)
        let monitor = DisplayPowerMonitor(readAllDisplaysAsleep: { true }, observeChanges: { _ in {} })
        let settingsToken = monitor.followSettings(model.settings)
        var creations = 0
        let quotaToken = CodexNotchDemand.observe(model, systemLocked: Just(false).eraseToAnyPublisher(),
            displaysAsleep: monitor.activeReadings, makeProvider: {
                creations += 1
                return CodexUsageProvider(readLimits: { throw CodexUsageError.missingEngine })
            })
        defer { quotaToken.cancel(); settingsToken.cancel(); monitor.stop(); model.codexUsage?.stop() }
        XCTAssertTrue(monitor.allDisplaysAsleep)
        XCTAssertEqual(creations, 0)
        prefs.set(["enableCodexUsage": false], forKey: "referenceSettingsUI")
        model.settings.reloadPreferences()
        XCTAssertFalse(monitor.allDisplaysAsleep)
        XCTAssertEqual(creations, 0, "shutting down a sleeping monitor must not start quota reads")
    }
}

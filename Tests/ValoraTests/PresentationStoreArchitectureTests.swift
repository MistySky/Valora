import Combine
import Foundation
import XCTest
@testable import Valora

@MainActor
final class PresentationStoreArchitectureTests: XCTestCase {
    func testFieldDeliveryStaysLocalAndSynchronous() throws {
        let suite = "valora.routing.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        var tokens = Set<AnyCancellable>()
        var global = 0
        var events: [String] = []
        model.objectWillChange.sink { global += 1 }.store(in: &tokens)
        for (name, updates) in [("notch", model.notchUpdates), ("player", model.playerUpdates),
                                ("progress", model.progressUpdates), ("lyrics", model.lyricsUpdates)] {
            updates.objectWillChange.sink { events.append(name) }.store(in: &tokens)
        }
        defer { tokens.removeAll() }
        model.playbackSource.name = "fixture"
        model.playbackSource.error = "offline"
        model.playbackSource.bundleIdentifier = "fixture.player"
        model.playbackSource.frontmostBundleIdentifier = "fixture.app"
        model.playbackSource.canSeek = true
        model.playbackSource.canSkip = true
        model.playbackSource.canControl = true
        model.playbackSource.revisionIdentity = "2"
        let device = AudioDevice(id: "device", name: "fixture", left: nil, right: nil,
                                 single: 42, active: true, isAirPods: false)
        model.connection.devices = [device]
        model.connection.toast = device
        model.connection.lowBattery = true
        model.connection.arrivalGeneration += 1
        model.connection.outputName = "fixture"
        model.lockScreen.isSessionLocked = true
        model.lockScreen.musicCardVisible = true
        model.lockScreen.indicator.beginLocking()
        model.lockScreen.notchMounted = true
        model.lockScreen.overlayReady = true
        model.lockScreen.notchGeometry = model.notchGeometry
        XCTAssertEqual(global, 0)
        XCTAssertEqual(events.filter { $0 == "notch" }.count, 12)
        XCTAssertEqual(events.filter { $0 == "player" }.count, 4)
        XCTAssertEqual(events.filter { $0 == "progress" }.count, 1)
        XCTAssertEqual(events.filter { $0 == "lyrics" }.count, 1)
        model.showsOutputVolume = true
        XCTAssertEqual(global, 1, "Expansion still belongs to the outer presentation")
    }

    func testDeviceAndLockUpdatesStayInsideTheOriginalWillSet() throws {
        let suite = "valora.routing.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        var published: [String] = []
        let token = model.notchUpdates.objectWillChange.sink {
            published.append("\(model.connection.arrivalGeneration)-\(model.lockScreen.indicator.phase)")
        }
        defer { token.cancel() }
        model.connection.arrivalGeneration = 1
        model.lockScreen.indicator.beginLocking()
        XCTAssertEqual(published, ["0-hidden", "1-hidden"])
        XCTAssertTrue(model.isLockTransitioning)
    }

    func testRetainedViewSubscriptionDoesNotOwnStoresOrFollowAnotherSession() throws {
        let suite = "valora.routing.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RevivalSettings(defaults: defaults)
        var model: AppModel? = AppModel(settings: settings)
        weak let source = model?.playbackSource
        weak let devices = model?.connection
        weak let lockScreen = model?.lockScreen
        var changes = 0
        let token = try XCTUnwrap(model?.notchUpdates.objectWillChange.sink { changes += 1 })
        defer { token.cancel() }
        model = nil
        XCTAssertNil(source)
        XCTAssertNil(devices)
        XCTAssertNil(lockScreen)
        let next = AppModel(settings: settings)
        next.playbackSource.canControl = true
        next.connection.arrivalGeneration = 1
        next.lockScreen.notchMounted = true
        XCTAssertEqual(changes, 0)
    }
}

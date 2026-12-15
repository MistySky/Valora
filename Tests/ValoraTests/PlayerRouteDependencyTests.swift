import Combine
import Observation
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class PlayerRouteDependencyTests: XCTestCase {
    @MainActor
    private final class ObservationProbe {
        private(set) var changed = false

        init(_ read: () -> Void) {
            withObservationTracking(read) {
                MainActor.assumeIsolated { self.changed = true }
            }
        }
    }

    private func withPlayer(_ body: (AppModel, MusicPlayerContent) throws -> Void) rethrows {
        let suite = "valora.player-route.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.output = AudioOutputState(uid: "a", name: "Fixture", kind: "bluetooth", volume: 0.4)
        let player = MusicPlayerContent(model: model, settings: model.settings, width: 345,
                                        compensatesForNotch: false, active: true,
                                        showsVolume: .constant(false))
        try body(model, player)
    }

    func testOnlyTheButtonReadsRouteWhilePlayerPassesTheVolumeBinding() {
        withPlayer { model, player in
            let parent = ObservationProbe { _ = player.outputButton }
            let button = player.outputButton
            let first = ObservationProbe { _ = button.body }
            model.output.volume = 0.75
            model.output.muted = true
            XCTAssertFalse(first.changed)
            model.output.uid = "b"
            XCTAssertTrue(first.changed)
            let second = ObservationProbe { _ = button.body }
            model.output.name = "Replacement"
            XCTAssertTrue(second.changed)
            XCTAssertFalse(parent.changed)
        }
    }

    func testMountedAccessoryUpdatesWhenDeviceModelArrivesAfterItsName() throws {
        try withPlayer { model, player in
            let renderer = ImageRenderer(content: player.outputButton.background(.black))
            renderer.scale = 1
            let first = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(first.width, 46)
            XCTAssertEqual(first.height, 44)
            XCTAssertEqual(model.audioOutputStore.route.symbol, "headphones")
            let change = expectation(description: "Output icon invalidated")
            let token = renderer.objectWillChange.first().sink { change.fulfill() }
            defer { token.cancel() }
            model.output.modelUID = "2014 4c"
            wait(for: [change], timeout: 1)
            let next = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(model.audioOutputStore.route.symbol, "airpods.pro")
            XCTAssertEqual(first.width, next.width)
            XCTAssertEqual(first.height, next.height)
        }
    }
}

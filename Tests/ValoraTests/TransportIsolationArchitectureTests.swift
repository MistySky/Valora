import XCTest
@testable import Valora

final class TransportIsolationArchitectureTests: XCTestCase {
    private let active = AudioDevice(id: "private-id", name: "private-name", left: 57, right: 62,
                                     single: nil, active: true, isAirPods: true, caseBattery: 90)

    func testAcceptanceWindowBeginsWithFirstQualifyingSnapshotAndExcludesIdentity() throws {
        var samples = NativeConnectedAudioSource.AcceptanceSamples()
        var inactive = active
        inactive.active = false
        var other = active
        other.isAirPods = false
        XCTAssertNil(samples.record([inactive, other], at: 1))
        let first = try XCTUnwrap(samples.record([inactive, active], at: 20))
        XCTAssertEqual(first, [["activeAirPods": 1, "elapsedMilliseconds": 0,
                                "left": 57, "right": 62, "displayBattery": 57]])
        let second = try XCTUnwrap(samples.record([active], at: 29.5))
        XCTAssertEqual(second.last?["elapsedMilliseconds"], 9_500)
        XCTAssertNil(samples.record([active], at: 30))
        XCTAssertEqual(first.count, 1)
    }

    func testSampleLimitBelongsToOneSource() {
        var current = NativeConnectedAudioSource.AcceptanceSamples()
        var replacement = NativeConnectedAudioSource.AcceptanceSamples()
        for i in 1...3 {
            XCTAssertEqual(current.record([active], at: Double(i))?.count, i)
        }
        XCTAssertNil(current.record([active], at: 4))
        XCTAssertEqual(replacement.record([active], at: 4)?.count, 1)
    }
}

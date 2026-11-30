import AppKit
import XCTest
@testable import Valora

final class NotchHeadphoneReadingsTests: XCTestCase {
    private func pair(modelUID: String = "2013", left: Int? = 88, right: Int? = 88,
                      single: Int? = nil, caseBattery: Int? = 61) -> AudioDevice {
        AudioDevice(id: "fixture", name: "My headphones", left: left, right: right, single: single,
                    active: true, isAirPods: true, modelUID: modelUID, caseBattery: caseBattery)
    }

    func testEqualReadingsMergeWithCompactModelSymbolAndKeepSeparateCase() {
        let device = pair(left: 0, right: 0)
        let values = NotchBatteryReading.readings(for: device)
        XCTAssertEqual(values, [.init(part: .pair, percent: 0), .init(part: .chargingCase, percent: 61)])
        XCTAssertEqual(values.first?.symbol(for: device), device.symbol)
        XCTAssertEqual(values.last?.symbol(for: device), "airpods.gen3.chargingcase.wireless")
    }

    func testSplitReadingsRetainMissingSideAndUnknownCase() {
        let device = pair(left: nil, right: 92, caseBattery: 0)
        let values = NotchBatteryReading.readings(for: device)
        XCTAssertEqual(values, [.init(part: .left, percent: nil), .init(part: .right, percent: 92),
                                .init(part: .chargingCase, percent: nil)])
        XCTAssertEqual(values.map { $0.symbol(for: device) },
                       ["airpod.gen3.left", "airpod.gen3.right", "airpods.gen3.chargingcase.wireless"])
    }

    func testMaxAndWholeDeviceReadingsDoNotInventPerEarValues() {
        let max = pair(modelUID: "200a", single: 0)
        XCTAssertEqual(NotchBatteryReading.readings(for: max), [.init(part: .device, percent: 0)])
        let aggregate = pair(modelUID: "", left: nil, right: nil, single: 70)
        XCTAssertEqual(NotchBatteryReading.readings(for: aggregate),
                       [.init(part: .device, percent: 70), .init(part: .chargingCase, percent: 61)])
        let absent = pair(left: nil, right: nil, single: 0, caseBattery: nil)
        XCTAssertEqual(NotchBatteryReading.readings(for: absent),
                       [.init(part: .left, percent: nil), .init(part: .right, percent: nil),
                        .init(part: .chargingCase, percent: nil)])
    }

    @MainActor
    func testSupportedModelsResolveEveryVisibleSystemGlyph() {
        for uid in ["", "2002", "200f", "2013", "201b", "200e", "2014", "2027", "200a", "202d"] {
            let device = pair(modelUID: uid, left: 96, right: 98, single: 75)
            let readings = NotchBatteryReading.readings(for: device)
            for name in [device.symbol] + readings.map({ $0.symbol(for: device) }) {
                XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
            }
        }
    }
}

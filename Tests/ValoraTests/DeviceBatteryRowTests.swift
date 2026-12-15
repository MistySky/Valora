import XCTest
@testable import Valora

@MainActor
final class DeviceBatteryRowTests: XCTestCase {
    private final class SilentSound: LowBatterySoundPlaying {
        func playLowBattery() {}
        func stopLowBattery() {}
    }

    private actor EmptySource: ConnectedAudioSource {
        func snapshot() async -> ConnectedAudioSnapshot {
            ConnectedAudioSnapshot(devices: [], output: "")
        }
    }

    private func device(_ name: String = "AirPods 3",
                        left: Int? = 85, right: Int? = 85, single: Int? = nil,
                        active: Bool = true, isAirPods: Bool = true,
                        modelUID: String = "2013 4c", id: String? = nil,
                        caseBattery: Int? = nil) -> AudioDevice {
        AudioDevice(id: id ?? name, name: name, left: left, right: right, single: single,
                    active: active, isAirPods: isAirPods, modelUID: modelUID,
                    caseBattery: caseBattery)
    }

    func testOnlyRecognizedAirPodsQualify() {
        let mxMaster = device("MX Master 3S", left: nil, right: nil, single: 80,
                              active: true, isAirPods: false, modelUID: "", id: "mx")
        XCTAssertNil(DeviceBatteryRow.connectedHeadphones([mxMaster]),
                     "a generic battery reading must not be treated as headphones")
        let keyboard = device("Magic Keyboard", left: 80, right: nil, active: true,
                              isAirPods: false, modelUID: "", id: "keyboard")
        XCTAssertNil(DeviceBatteryRow.connectedHeadphones([keyboard]))
    }

    func testSelectionPrefersActiveAirPods() {
        let inactive = device("AirPods", left: 40, right: 40, active: false, id: "inactive")
        let active = device("AirPods Pro", left: 85, right: 78, active: true, id: "active")
        XCTAssertEqual(DeviceBatteryRow.connectedHeadphones([inactive, active])?.id,
                       "active")
        XCTAssertEqual(DeviceBatteryRow.connectedHeadphones([inactive])?.id,
                       "inactive")
    }

    func testLateSnapshotWithoutDeviceRemovesRow() {
        let suite = "com.wangqing.valora.device-row.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RevivalSettings(defaults: defaults)
        settings.bluetoothEnabled = true
        let model = AppModel(settings: settings)
        let controller = ConnectivityController(model, source: EmptySource(), sound: SilentSound())
        controller.verificationApply(ConnectedAudioSnapshot(devices: [device()], output: "AirPods"))
        XCTAssertNotNil(model.expandedMonitorDevice)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [], output: ""))
        XCTAssertNil(model.expandedMonitorDevice,
                     "a late/empty snapshot must remove the stale battery row")
        controller.stop()
    }

}

@MainActor
final class DeviceBatteryCaseAndNameTests: XCTestCase {
    private func device(_ name: String = "AirPods 3",
                        left: Int? = 85, right: Int? = 85, single: Int? = nil,
                        caseBattery: Int? = nil, modelUID: String = "2013 4c",
                        isAirPods: Bool = true) -> AudioDevice {
        AudioDevice(id: name, name: name, left: left, right: right, single: single,
                    active: true, isAirPods: isAirPods, modelUID: modelUID,
                    caseBattery: caseBattery)
    }

    func testCaseBatteryRules() {
        XCTAssertEqual(device(caseBattery: 62).nonzeroCaseBattery, 62)
        XCTAssertEqual(device(caseBattery: 100).nonzeroCaseBattery, 100)
        for invalid: Int? in [0, 101, -1, nil] {
            XCTAssertNil(device(caseBattery: invalid).nonzeroCaseBattery)
        }
    }

    func testGenerationNamesAndRealNameFallback() {
        let cases: [(String, String)] = [
            ("2002 4c", "AirPods"), ("200f 4c", "AirPods 2"),
            ("2013 4c", "AirPods 3"), ("201b 4c", "AirPods 4"),
            ("200e 4c", "AirPods Pro"), ("2014 4c", "AirPods Pro 2"),
            ("2027 4c", "AirPods Pro 3"), ("200a 4c", "AirPods Max"),
            ("201f 4c", "AirPods Max 2")
        ]
        for (modelUID, expected) in cases {
            XCTAssertEqual(device(modelUID: modelUID).airPodsModel?.displayName, expected, modelUID)
        }
        let custom = device("My AirPods", modelUID: "unknown-token")
        XCTAssertNil(custom.airPodsModel)
        XCTAssertEqual(custom.name, "My AirPods")
    }

    func testNativeSourceParsesCaseFieldAndRejectsInvalidValues() {
        func row(caseValue: Any?) -> [String: Any] {
            var row: [String: Any] = ["id": "fixture", "name": "AirPods 3",
                                      "left": 85, "right": 78, "single": -1,
                                      "active": true, "airpods": true, "modelUID": "2013 4c"]
            if let caseValue { row["case"] = caseValue }
            return row
        }
        XCTAssertEqual(NativeConnectedAudioSource.device(from: row(caseValue: 62))?.caseBattery, 62)
        XCTAssertEqual(NativeConnectedAudioSource.device(from: row(caseValue: 0))?.caseBattery, 0)
        XCTAssertEqual(NativeConnectedAudioSource.device(from: row(caseValue: 100))?.caseBattery, 100)
        XCTAssertNil(NativeConnectedAudioSource.device(from: row(caseValue: 101))?.caseBattery)
        XCTAssertNil(NativeConnectedAudioSource.device(from: row(caseValue: -1))?.caseBattery)
        XCTAssertNil(NativeConnectedAudioSource.device(from: row(caseValue: 255))?.caseBattery)
        XCTAssertNil(NativeConnectedAudioSource.device(from: row(caseValue: nil))?.caseBattery)
    }

    func testCaseDisappearsWithDisconnectedSnapshot() {
        let suite = "com.wangqing.valora.device-case.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RevivalSettings(defaults: defaults)
        settings.bluetoothEnabled = true
        let model = AppModel(settings: settings)
        final class Silent: LowBatterySoundPlaying { func playLowBattery() {} }
        final class Empty: ConnectedAudioSource {
            func snapshot() async -> ConnectedAudioSnapshot {
                ConnectedAudioSnapshot(devices: [], output: "")
            }
        }
        let controller = ConnectivityController(model, source: Empty(), sound: Silent())
        controller.verificationApply(ConnectedAudioSnapshot(
            devices: [device(caseBattery: 62)], output: "AirPods"))
        XCTAssertEqual(model.expandedMonitorDevice?.nonzeroCaseBattery, 62)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [], output: ""))
        XCTAssertNil(model.expandedMonitorDevice)
        controller.stop()
    }
}

@MainActor
final class DeviceBatteryProductIDTests: XCTestCase {
    private func row(_ values: [String: Any]) -> [String: Any] {
        var base: [String: Any] = ["id": "fixture", "name": "Custom AirPods",
                                   "active": true, "airpods": false, "modelUID": ""]
        values.forEach { base[$0.key] = $0.value }
        return base
    }

    func testPnPProductIDIdentifiesAirPods3WhenCoreAudioOutputIsSpeaker() {
        let parsed = NativeConnectedAudioSource.device(from: row([
            "productID": 0x2013, "vendorID": 0x004C, "modelUID": "Speaker",
            "name": "Custom AirPods", "left": 85, "right": 78, "case": 62
        ]))
        XCTAssertEqual(parsed?.airPodsModel, .airPods3)
        XCTAssertTrue(parsed?.isAirPods == true)
        XCTAssertEqual(parsed?.airPodsModel?.displayName, "AirPods 3")
        XCTAssertEqual(parsed?.left, 85)
        XCTAssertEqual(parsed?.right, 78)
        XCTAssertEqual(parsed?.nonzeroCaseBattery, 62)
    }

    func testSpecificProductIDBeatsGenericCoreAudio2002() {
        let parsed = NativeConnectedAudioSource.device(from: row([
            "productID": 0x2013, "vendorID": 0x004C, "modelUID": "2002 4c"
        ]))
        XCTAssertEqual(parsed?.airPodsModel, .airPods3,
                       "a generic 2002 CoreAudio token must not override the real product ID")
    }

    func testGenericProductID2002RemainsAirPodsWhenItIsTheRealProduct() {
        let parsed = NativeConnectedAudioSource.device(from: row([
            "productID": 0x2002, "vendorID": 0x004C, "modelUID": "2013 4c"
        ]))
        XCTAssertEqual(parsed?.airPodsModel, .airPods)
        XCTAssertEqual(parsed?.airPodsModel?.displayName, "AirPods")
    }

    func testNonAppleVendorDoesNotMapProductID() {
        let parsed = NativeConnectedAudioSource.device(from: row([
            "productID": 0x2013, "vendorID": 0x1234, "modelUID": "", "airpods": true
        ]))
        XCTAssertNil(parsed?.airPodsModel)
        XCTAssertEqual(parsed?.name, "Custom AirPods", "unknown model keeps the real Bluetooth name")
    }

    func testInactiveAirPodsIsSelectedWhileSpeakerIsCurrentOutput() {
        let speaker = AudioDevice(id: "speaker", name: "MacBook Speakers", left: nil, right: nil,
                                  single: nil, active: true, isAirPods: false, modelUID: "Speaker")
        let airpods = AudioDevice(id: "airpods", name: "Custom AirPods", left: 85, right: 78,
                                  single: nil, active: false, isAirPods: true,
                                  modelUID: "", caseBattery: 62,
                                  productID: 0x2013, vendorID: 0x004C)
        let display = DeviceBatteryRow.connectedHeadphones([speaker, airpods])
        XCTAssertEqual(display?.id, "airpods")
        XCTAssertEqual(display?.airPodsModel?.displayName, "AirPods 3")
    }

    func testUnknownProductIDFallsBackToRealDeviceName() {
        let parsed = NativeConnectedAudioSource.device(from: row([
            "productID": 0x9999, "vendorID": 0x004C, "modelUID": "", "airpods": true,
            "name": "My AirPods"
        ]))
        XCTAssertNil(parsed?.airPodsModel)
        XCTAssertEqual(parsed?.name, "My AirPods")
    }
}

@MainActor
final class DeviceBatteryMetadataCacheTests: XCTestCase {
    private final class Silent: LowBatterySoundPlaying { func playLowBattery() {} }
    private final class Empty: ConnectedAudioSource {
        func snapshot() async -> ConnectedAudioSnapshot {
            ConnectedAudioSnapshot(devices: [], output: "")
        }
    }

    private func connectedPair(_ id: String, caseBattery: Int?) -> ConnectedAudioSnapshot {
        let device = AudioDevice(id: id, name: "AirPods", left: nil, right: nil, single: nil,
                                 active: false, isAirPods: true, modelUID: "2013 4c",
                                 caseBattery: caseBattery)
        return ConnectedAudioSnapshot(devices: [device], output: "Speaker")
    }

    func testRecreatedControllerRestoresLastNonzeroCaseForTheSameStablePair() {
        let suite = "com.wangqing.valora.case-relaunch.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let pair = "001122334455"
        let fallback = "AirPods\u{0}2013 4c"
        do {
            let model = AppModel(settings: RevivalSettings(defaults: UserDefaults(suiteName: suite)!))
            model.settings.bluetoothEnabled = true
            let controller = ConnectivityController(model, source: Empty(), sound: Silent())
            controller.start(polling: false)
            controller.verificationApply(connectedPair(pair, caseBattery: 72))
            controller.verificationApply(connectedPair(pair, caseBattery: 63))
            for missing: Int? in [0, nil, 101, -1] {
                controller.verificationApply(connectedPair(pair, caseBattery: missing))
                XCTAssertEqual(model.connection.devices.first?.nonzeroCaseBattery, 63)
            }
            controller.verificationApply(connectedPair(fallback, caseBattery: 88))
            controller.stop()
        }

        let model = AppModel(settings: RevivalSettings(defaults: UserDefaults(suiteName: suite)!))
        let controller = ConnectivityController(model, source: Empty(), sound: Silent())
        controller.start(polling: false)
        defer { controller.stop() }
        XCTAssertTrue(model.connection.devices.isEmpty)
        controller.verificationApply(connectedPair("aabbccddeeff", caseBattery: 0))
        XCTAssertNil(model.connection.devices.first?.nonzeroCaseBattery)
        controller.verificationApply(connectedPair(fallback, caseBattery: nil))
        XCTAssertNil(model.connection.devices.first?.nonzeroCaseBattery, "A shared name/model fallback cannot identify a pair")
        controller.verificationApply(connectedPair(pair, caseBattery: 0))
        XCTAssertEqual(model.expandedMonitorDevice?.nonzeroCaseBattery, 63)
        XCTAssertNil(model.expandedMonitorDevice?.left)
        XCTAssertNil(model.expandedMonitorDevice?.right)
    }

    func testReenablingConnectivityRestoresCaseOnlyWhenPairReconnects() {
        let suite = "com.wangqing.valora.case-reenable.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.settings.bluetoothEnabled = true
        let controller = ConnectivityController(model, source: Empty(), sound: Silent())
        controller.start(polling: false)
        defer { controller.stop() }
        let pair = "001122334455"
        controller.verificationApply(connectedPair(pair, caseBattery: 72))
        model.settings.bluetoothEnabled = false
        controller.verificationApply(connectedPair(pair, caseBattery: 25))
        XCTAssertTrue(model.connection.devices.isEmpty)
        model.settings.bluetoothEnabled = true
        XCTAssertTrue(model.connection.devices.isEmpty)
        controller.verificationApply(connectedPair(pair, caseBattery: nil))
        XCTAssertEqual(model.connection.devices.first?.nonzeroCaseBattery, 72)
    }

    func testTransientGapsKeepModelAndLastNonzeroCaseReadingForTheSamePair() {
        let suite = "com.wangqing.valora.device-model-cache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RevivalSettings(defaults: defaults)
        settings.bluetoothEnabled = true
        let model = AppModel(settings: settings)
        let controller = ConnectivityController(model, source: Empty(), sound: Silent())

        let confirmed = AudioDevice(id: "same", name: "Custom AirPods",
                                    left: 85, right: 78, single: nil,
                                    active: false, isAirPods: true, modelUID: "",
                                    caseBattery: 62, productID: 0x2013, vendorID: 0x004C)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [confirmed], output: "Speaker"))
        XCTAssertEqual(model.connection.devices.first?.airPodsModel, .airPods3)
        XCTAssertEqual(model.expandedMonitorDevice?.airPodsModel?.displayName, "AirPods 3")

        let transient = AudioDevice(id: "same", name: "Custom AirPods",
                                    left: nil, right: nil, single: nil,
                                    active: false, isAirPods: true, modelUID: "",
                                    caseBattery: nil, productID: nil, vendorID: nil)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [transient], output: "Speaker"))
        let current = model.expandedMonitorDevice
        XCTAssertEqual(current?.airPodsModel?.displayName, "AirPods 3", "confirmed model survives a transient metadata gap")
        XCTAssertNil(current?.left)
        XCTAssertNil(current?.right)
        XCTAssertEqual(current?.nonzeroCaseBattery, 62)

        var update = transient
        update.caseBattery = 0
        controller.verificationApply(ConnectedAudioSnapshot(devices: [update], output: "Speaker"))
        XCTAssertEqual(model.connection.devices.first?.caseBattery, 62)
        update.caseBattery = 48
        controller.verificationApply(ConnectedAudioSnapshot(devices: [update], output: "Speaker"))
        XCTAssertEqual(model.connection.devices.first?.caseBattery, 48)

        controller.verificationApply(ConnectedAudioSnapshot(devices: [], output: ""))
        XCTAssertNil(model.expandedMonitorDevice,
                     "disconnect hides the row even though model metadata may remain cached")
        var otherPair = transient
        otherPair.id = "another"
        otherPair.caseBattery = 0
        controller.verificationApply(ConnectedAudioSnapshot(devices: [otherPair], output: "Speaker"))
        XCTAssertNil(model.expandedMonitorDevice?.nonzeroCaseBattery)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [transient], output: "Speaker"))
        XCTAssertEqual(model.connection.devices.first?.caseBattery, 48)
        controller.stop()
    }
}

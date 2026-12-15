import Foundation
import CoreBluetooth
import NativeBridge
import ReferenceCore
import Synchronization

/// Sendable snapshot crossing from the bounded native query queue to the
/// MainActor controller. No AppKit objects are stored in AudioDevice.
struct ConnectedAudioSnapshot: Sendable {
    var devices: [AudioDevice]
    var output: String
}

protocol ConnectedAudioSource: Sendable {
    func snapshot() async -> ConnectedAudioSnapshot
}

/// IOBluetooth can block while initializing its service. The synchronous
/// IOBluetooth/CoreAudio read runs on one utility queue; the controller keeps
/// at most one such request in flight and ignores expired generations.
final class NativeConnectedAudioSource: ConnectedAudioSource {
    private let queue = DispatchQueue(label: "com.wangqing.valora.connectivity.devices",
                                      qos: .utility)

    private let acceptance = Mutex(AcceptanceSamples())

    func snapshot() async -> ConnectedAudioSnapshot {
        await queue.readUnlessCancelled { self.read() }
            ?? ConnectedAudioSnapshot(devices: [], output: "")
    }

    private func read() -> ConnectedAudioSnapshot {
        let raw = ARConnectedAudioDevices() as? [[String: Any]] ?? []
        let devices = raw.compactMap(Self.device(from:))
        recordAcceptanceSample(devices)
        return ConnectedAudioSnapshot(devices: devices, output: ARDefaultAudioOutputName())
    }

    /// Pure row -> AudioDevice mapping (kept separate so the `case` field
    /// wiring can be tested without touching IOBluetooth).
    static func device(from row: [String: Any]) -> AudioDevice? {
        func validBattery(_ value: Any?) -> Int? {
            guard let number = value as? NSNumber else { return nil }
            let battery = number.intValue
            return (0...100).contains(battery) ? battery : nil
        }
        func validString(_ value: Any?) -> String {
            (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        func validID(_ value: Any?) -> UInt16? {
            guard let number = value as? NSNumber else { return nil }
            let raw = number.intValue
            guard raw > 0, raw <= 0xFFFF else { return nil }
            return UInt16(raw)
        }
        let name = validString(row["name"])
        let modelUID = validString(row["modelUID"])
        let id = validString(row["id"]).isEmpty
            ? "\(name)\u{0}\(modelUID)" : validString(row["id"])
        guard !id.isEmpty else { return nil }
        let productID = validID(row["productID"])
        let vendorID = validID(row["vendorID"])
        let pnpModel = productID.flatMap { product -> AirPodsModel? in
            guard vendorID == nil || vendorID == 0x004C else { return nil }
            return AirPodsModel.identify(productID: product)
        }
        let isAirPods = (row["airpods"] as? Bool ?? false)
            || AirPodsModel.identify(modelUID: modelUID) != nil
            || pnpModel != nil
        return AudioDevice(
            id: id, name: name.isEmpty ? "Bluetooth device" : name,
            left: validBattery(row["left"]), right: validBattery(row["right"]),
            single: validBattery(row["single"]),
            active: row["active"] as? Bool ?? false,
            isAirPods: isAirPods, modelUID: modelUID,
            rawColorID: (row["colorID"] as? NSNumber)?.intValue,
            caseBattery: validBattery(row["case"]),
            productID: productID,
            vendorID: vendorID)
    }

    /// Local acceptance bundles retain at most three sanitized readings in
    /// the ten seconds after the first active headset. Never retain a device.
    struct AcceptanceSamples {
        private var readings: [[String: Int]] = []
        private var startedAt: TimeInterval?

        mutating func record(_ devices: [AudioDevice], at now: @autoclosure () -> TimeInterval) -> [[String: Int]]? {
            guard readings.count < 3,
                  let device = devices.first(where: { $0.active && $0.isAirPods }) else { return nil }
            let time = now()
            let start = startedAt ?? time
            guard time - start < 10 else { return nil }
            startedAt = start
            var sample = ["activeAirPods": 1, "elapsedMilliseconds": Int((time - start) * 1000)]
            sample["modelGeneration"] = device.airPodsModel?.rawValue
            sample["left"] = device.left
            sample["right"] = device.right
            sample["single"] = device.single
            sample["displayBattery"] = device.battery
            readings.append(sample)
            return readings
        }
    }

    private func recordAcceptanceSample(_ devices: [AudioDevice]) {
        guard Bundle.main.object(forInfoDictionaryKey: "ValoraDeviceAcceptanceSample") as? Bool == true,
              CBManager.authorization == .allowedAlways else { return }
        let readings = acceptance.withLock { $0.record(devices, at: ProcessInfo.processInfo.systemUptime) }
        guard let readings else { return }
        let directory = URL(fileURLWithPath: "/private/tmp/valora-v0035-device-acceptance", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let data = try JSONSerialization.data(withJSONObject: readings, options: [.prettyPrinted, .sortedKeys])
            let file = directory.appendingPathComponent("readings.json")
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { /* Diagnostics cannot affect normal recognition or playback. */ }
    }

}

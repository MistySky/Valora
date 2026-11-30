/// Selects the connected AirPods and validates their notch readings.
enum DeviceBatteryRow {
    static func connectedHeadphones(_ devices: [AudioDevice]) -> AudioDevice? {
        let candidates = devices.filter(isRecognizedAirPods)
        return candidates.first(where: { $0.active }) ?? candidates.first
    }

    static func isRecognizedAirPods(_ device: AudioDevice) -> Bool {
        device.isAirPods || device.airPodsModel != nil
    }

    /// 0 is a real reading; nil/negative/>100 are unavailable.
    static func valid(_ value: Int?) -> Int? {
        guard let value, (0...100).contains(value) else { return nil }
        return value
    }
}

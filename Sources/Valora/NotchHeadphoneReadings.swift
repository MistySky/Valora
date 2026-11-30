import SwiftUI
import ReferenceCore

/// The same glyph canvas is used in the compact summary and the expanded strip.
struct NotchHeadphoneGlyph: View {
    static let side: CGFloat = 14
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .resizable().scaledToFit()
            .frame(width: Self.side, height: Self.side)
            .accessibilityHidden(true)
    }
}

struct NotchBatteryReading: Equatable {
    enum Part: String {
        case pair = "双耳"
        case left = "左耳"
        case right = "右耳"
        case device = "耳机"
        case chargingCase = "充电盒"
    }

    let part: Part
    let percent: Int?

    static func readings(for device: AudioDevice) -> [Self] {
        let model = device.airPodsModel
        if model == .max || model == .max2 || !DeviceBatteryRow.isRecognizedAirPods(device) {
            return [Self(part: .device, percent: DeviceBatteryRow.valid(device.battery))]
        }

        let left = DeviceBatteryRow.valid(device.left)
        let right = DeviceBatteryRow.valid(device.right)
        let ears: [Self]
        if let left, left == right {
            ears = [Self(part: .pair, percent: left)]
        } else if left == nil, right == nil, let value = DeviceBatteryRow.valid(device.battery) {
            ears = [Self(part: .device, percent: value)]
        } else {
            ears = [Self(part: .left, percent: left), Self(part: .right, percent: right)]
        }
        return ears + [Self(part: .chargingCase, percent: device.nonzeroCaseBattery)]
    }

    func symbol(for device: AudioDevice) -> String {
        switch part {
        case .device, .pair:
            return device.symbol
        case .left, .right:
            let suffix = part == .left ? ".left" : ".right"
            switch device.airPodsModel {
            case .airPods3: return "airpod.gen3" + suffix
            case .airPods4: return "airpods.gen4" + suffix
            case .pro, .pro2, .pro3: return device.symbol + suffix
            default: return "airpod" + suffix
            }
        case .chargingCase:
            switch device.airPodsModel {
            case .airPods3, .airPods4, .pro, .pro2, .pro3:
                return device.symbol + ".chargingcase.wireless"
            default:
                return "airpods.chargingcase"
            }
        }
    }
}

struct NotchHeadphoneReadings: View {
    let device: AudioDevice

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: device.airPodsModel?.displayName ?? device.name)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                ForEach(NotchBatteryReading.readings(for: device), id: \.part) { reading in
                    HStack(spacing: 4) {
                        NotchHeadphoneGlyph(symbol: reading.symbol(for: device))
                        Text(verbatim: reading.percent.map { "\($0)%" } ?? "--%")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: reading.part.rawValue + "电量"))
                    .accessibilityValue(Text(verbatim: reading.percent.map { "\($0)%" } ?? "不可用"))
                }
            }
            .fixedSize()
            .font(.system(size: 11.5, weight: .medium))
            .monospacedDigit()
        }
        .foregroundStyle(.white)
    }
}

import SwiftUI

extension AppModel {
    var eligibleForIdleStatus: Bool {
        hasIdleStatusLocation && presentation.phase == .collapsed && compactMusicRetraction == nil && !showsMusicActivity
            && connection.toast == nil && (settings.musicPreferences.showLyrics || !songPeek.visible)
            && !screenHidden && notchSurfaceOnScreen && settings.showNotch
    }
}

/// The normal compact surface owns timing; its center readouts have no separate deadline.
struct IdleNotchStatus: View {
    let quota: CodexUsageProvider?
    let device: AudioDevice?

    static let mark: NSImage = {
        let url = Bundle.main.url(forResource: "ChatGPTMark", withExtension: "png")
            ?? Bundle.module.url(forResource: "ChatGPTMark", withExtension: "png")
        return url.flatMap(NSImage.init(contentsOf:)) ?? NSImage()
    }()

    var body: some View {
        let remaining = quota?.snapshot.idleRemainingPercent
        let battery = DeviceBatteryRow.valid(device?.battery)
        HStack(spacing: 6) {
            if let remaining {
                HStack(spacing: 3) {
                    Image(nsImage: Self.mark).renderingMode(.template).resizable()
                        .scaledToFit().frame(width: NotchHeadphoneGlyph.side, height: NotchHeadphoneGlyph.side)
                    Text("\(remaining)%")
                }.accessibilityElement(children: .ignore)
                    .accessibilityLabel("Codex 剩余 \(remaining)%")
            }
            if remaining != nil && battery != nil {
                Rectangle().fill(.white.opacity(0.3)).frame(width: 1, height: 10)
            }
            if let device, let battery {
                HStack(spacing: 3) {
                    NotchHeadphoneGlyph(symbol: device.symbol)
                    Text("\(battery)%")
                }.accessibilityElement(children: .ignore)
                    .accessibilityLabel("耳机电量 \(battery)%")
            }
        }
        .font(.system(size: 11, weight: .medium)).monospacedDigit()
        .fixedSize().foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

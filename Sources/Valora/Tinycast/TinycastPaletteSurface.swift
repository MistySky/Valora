// Tinycast, Copyright (C) 2026 Abue Ammar
// SPDX-License-Identifier: AGPL-3.0-or-later
// Upstream: https://github.com/abue-ammar/tinycast/tree/ea30b309809b1337a7716c4239a28a119d831fc5
// Tinycast/Features/Launcher/UI/CompactBar.swift, Tinycast/Palette/RootPaletteView.swift,
// Tinycast/Palette/PalettePlacement.swift, Tinycast/Palette/PaletteWindowController.swift,
// and Tinycast/DesignSystem/Theme.swift.
// Valora centers the launcher on the chosen screen and uses a native Liquid
// Glass surface and rounded outline based on the supplied HapiGo reference.

import AppKit
import SwiftUI

enum TinycastPalettePlacement {
    @MainActor static func frame(in bounds: CGRect) -> CGRect {
        let size = LauncherPanelContent.fullSize
        let width = min(size.width, max(1, bounds.width - 24))
        let height = min(size.height, max(1, bounds.height - 24))
        return CGRect(x: (bounds.midX - width / 2).rounded(), y: (bounds.midY - height / 2).rounded(),
                      width: width, height: height)
    }
}

private struct LauncherBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        LauncherPanelBackdrop(reduceTransparency: reduceTransparency)
    }
}

struct LauncherPanelBackdrop: View {
    let reduceTransparency: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: LauncherPanelSurface.outerCornerRadius, style: .continuous)
        Group {
            if reduceTransparency {
                outline.fill(Color(nsColor: .textBackgroundColor))
            } else if colorScheme == .light {
                // Keep the white wash above the glass so its material doesn't gray the wash.
                Color.clear.glassEffect(.regular, in: outline)
                    .overlay { outline.fill(Color.white.opacity(0.60)) }
            } else {
                Color.clear.glassEffect(.regular, in: outline)
                    .background { outline.fill(Color(nsColor: .textBackgroundColor).opacity(0.60)) }
            }
        }
        .clipShape(outline)
        .overlay { outline.strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private final class LauncherBackgroundHost: NSHostingView<LauncherBackground> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
class LauncherPanelSurface: NSView {
    static let outerCornerRadius: CGFloat = 17
    static let accentColor = NSColor(srgbRed: 36 / 255, green: 122 / 255, blue: 1, alpha: 1)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let background = LauncherBackgroundHost(rootView: LauncherBackground())
        background.sizingOptions = []
        background.safeAreaRegions = []
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
    }

    required init?(coder: NSCoder) { nil }
}

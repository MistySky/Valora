// Tinycast, Copyright (C) 2026 Abue Ammar
// SPDX-License-Identifier: AGPL-3.0-or-later
// Upstream: abue-ammar/tinycast @ ea30b309809b1337a7716c4239a28a119d831fc5
// Tinycast/Features/Launcher/UI/LauncherList.swift (AppRow) and
// Tinycast/DesignSystem/Theme.swift (standard row metrics and color ramp).
// Adapted for Valora on 2026-11-30. The installed-app row gets its icon, alias,
// selection and pointer state from the enclosing AppKit table.
import SwiftUI

struct TinycastAppRow: View {
    let name: String
    let alias: String
    let icon: NSImage
    var selected: Bool
    var hovered: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(name: String, alias: String, icon: NSImage,
         selected: Bool, hovered: Bool) {
        self.name = name
        self.alias = alias
        self.icon = icon
        self.selected = selected
        self.hovered = hovered
    }

    private func ramp(dark: Double, light: Double) -> Color {
        colorScheme == .dark ? .white.opacity(dark) : .black.opacity(light)
    }

    private var fill: Color {
        if selected {
            return contrast == .increased
                ? Color(.sRGB, red: 0.04, green: 0.28, blue: 0.66)
                : Color(nsColor: LauncherPanelSurface.accentColor)
        }
        if hovered { return ramp(dark: 0.13, light: 0.09) }
        return .clear
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
            Text(name)
                .font(.system(size: 14))
                .foregroundStyle(selected ? Color.white : Color(nsColor: .textColor))
                .lineLimit(1)
                .layoutPriority(1)
            if !alias.isEmpty {
                Text(alias)
                    .font(.callout)
                    .foregroundStyle(selected ? Color.white : .secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(selected ? .black.opacity(0.15) : ramp(dark: 0.10, light: 0.08)))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12,
                             style: .continuous)
                .fill(fill))
        .accessibilityHidden(true) // The AppKit cell exposes one combined label.
    }
}

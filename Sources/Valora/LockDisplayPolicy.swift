import AppKit
import ColorSync
import ReferenceCore

/// The desktop notch and lock surfaces share the same active display targets.
enum LockDisplayPolicy {
    static let mainDisplay = "Main display"

    /// Store the hardware UUID independently of its name and current arrangement.
    static func selectionKey(for display: DisplayDescriptor) -> String {
        if let id = UInt32(display.id),
           let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
            return "display:" + (CFUUIDCreateString(nil, uuid) as String)
        }
        return "display:" + display.id
    }

    static func select(from displays: [DisplayDescriptor],
                       preference: String = LockMusicPreferences.automaticDisplay) -> DisplayDescriptor? {
        if preference == "All displays" { return displays.first(where: \.isActive) }
        return SettingsDisplayCatalog.target(preference, in: displays)
    }

    static func targets(from displays: [DisplayDescriptor], preference: String) -> [DisplayDescriptor] {
        if preference == "All displays" { return displays.filter(\.isActive) }
        return select(from: displays, preference: preference).map { [$0] } ?? []
    }

    static func availableDisplays() -> [DisplayDescriptor] {
        NSScreen.screens.map(DisplayDescriptor.init(screen:))
    }

    /// Preserve the lock screen's conservative fallback during display changes:
    /// a positive safe area suppresses simulation even if an auxiliary area
    /// is temporarily missing. Desktop layout passes the setting through.
    static func geometry(for display: DisplayDescriptor, simulated: Bool = false) -> NotchGeometry {
        display.notchGeometry(simulated: simulated && !(display.safeAreaTop > 0))
    }
}

import AppKit
import ReferenceCore

enum SettingsDisplayCatalog {
    static let builtIn = "Built-in display"

    static func key(for display: DisplayDescriptor) -> String {
        display.isBuiltIn ? builtIn : LockDisplayPolicy.selectionKey(for: display)
    }

    /// Migrate legacy settings without saving a temporary fallback as the user's choice.
    static func preferredKey(_ selection: String?, in displays: [DisplayDescriptor]) -> String? {
        switch selection {
        case nil, "", "Main display", "All displays", LockMusicPreferences.automaticDisplay:
            return target(selection, in: displays).map(key(for:))
        case let selection?:
            return match(selection, in: displays.filter(\.isActive)).map(key(for:)) ?? selection
        }
    }

    /// Resolve the saved preference against the currently active screens.
    static func target(_ selection: String?, in displays: [DisplayDescriptor]) -> DisplayDescriptor? {
        let active = displays.filter(\.isActive)
        if selection == "Main display" { return active.first }
        if let selection, let chosen = match(selection, in: active) { return chosen }
        return active.first(where: \.isBuiltIn) ?? active.first
    }

    private static func match(_ selection: String, in active: [DisplayDescriptor]) -> DisplayDescriptor? {
        if selection == builtIn { return active.first(where: \.isBuiltIn) }
        if selection.hasPrefix("display:") {
            return active.first { LockDisplayPolicy.selectionKey(for: $0) == selection }
        }
        return active.first { $0.name == selection }
    }

    static func menuChoices(for displays: [DisplayDescriptor]) -> [(key: String, title: String)] {
        let active = displays.filter(\.isActive)
        let externals = active.filter { !$0.isBuiltIn }
        let groups = Dictionary(grouping: externals, by: \.name)
        return (active.filter(\.isBuiltIn) + externals).map { display in
            let key = key(for: display)
            if display.isBuiltIn { return (key, SettingsText.localized(builtIn)) }
            if let group = groups[display.name], group.count > 1, let index = group.firstIndex(of: display) {
                return (key, "\(display.name) (\(index + 1))")
            }
            return (key, display.name)
        }
    }

    static func selectedScreens(_ selection: String) -> [NSScreen] {
        selectedScreens(selection, in: NSScreen.screens, describe: DisplayDescriptor.init(screen:))
    }

    static func selectedScreens<Screen>(_ selection: String, in screens: [Screen],
                                        describe: (Screen) -> DisplayDescriptor) -> [Screen] {
        // Read AppKit geometry and display activity once per screen. Rebuild
        // on every refresh so a reconnect or a main display change is immediate.
        let displays = screens.map(describe)
        guard let chosen = target(selection, in: displays) else { return [] }
        return zip(screens, displays).compactMap { screen, display in
            display.id == chosen.id ? screen : nil
        }
    }

    static func symbol(for selection: String) -> String {
        selection == builtIn ? "laptopcomputer" : "display"
    }
}

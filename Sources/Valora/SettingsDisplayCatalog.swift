import AppKit
import ReferenceCore

enum SettingsDisplayCatalog {
    static let builtIn = "Built-in display"

    static func key(for display: DisplayDescriptor) -> String {
        display.isBuiltIn ? builtIn : LockDisplayPolicy.selectionKey(for: display)
    }

    /// Resolve old main/all/name preferences and disconnected hardware to one active screen.
    static func target(_ selection: String?, in displays: [DisplayDescriptor]) -> DisplayDescriptor? {
        let active = displays.filter(\.isActive)
        if selection == "Main display" { return active.first }
        if let selection, let match = active.first(where: {
            key(for: $0) == selection || $0.name == selection || LockDisplayPolicy.selectionKey(for: $0) == selection
        }) { return match }
        return active.first(where: \.isBuiltIn) ?? active.first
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
        let screens = NSScreen.screens
        guard let chosen = target(selection, in: screens.map(DisplayDescriptor.init(screen:))) else { return [] }
        return screens.filter { DisplayDescriptor(screen: $0).id == chosen.id }
    }

    static func symbol(for selection: String) -> String {
        selection == builtIn ? "laptopcomputer" : "display"
    }
}

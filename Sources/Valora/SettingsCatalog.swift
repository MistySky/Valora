import SwiftUI
import ReferenceCore
import Combine

// Settings pages requested for this candidate. Names/order follow
// reference-ui/settings-ax.json (Alcove 1.7.9); the archived page inventory is
// not migrated.
enum SettingsPage: String, CaseIterable, Identifiable {
    // Stored identity/raw values stay stable; the sidebar groups are the
    // single source of presentation order.
    case general = "General"
    case nowPlaying = "Now Playing"
    case lockScreen = "Lock Screen"
    case connectivity = "Connectivity"
    case systemMonitor = "System Monitor"
    case codexUsage = "Codex Usage"
    case calendar = "Calendar"
    case about = "About"
    var id: String { rawValue }
    var displayTitle: String { SettingsText.localized(rawValue) }
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .nowPlaying: return "play.fill"
        case .lockScreen: return "lock.fill"
        case .connectivity: return "headphones"
        case .systemMonitor: return "chart.bar.xaxis"
        case .codexUsage: return "sparkles"
        case .calendar: return "calendar"
        case .about: return "info.circle.fill"
        }
    }
    var color: Color {
        switch self {
        case .general: return .gray
        case .nowPlaying, .calendar: return Color(red: 0.98, green: 0.22, blue: 0.40)
        case .lockScreen: return Color(white: 0.16)
        case .connectivity: return Color(red: 0, green: 0.75, blue: 0.54)
        case .systemMonitor: return Color(red: 0.25, green: 0.55, blue: 1)
        case .codexUsage: return Color(white: 0.28)
        case .about: return .gray
        }
    }
    var scrolls: Bool { self != .connectivity }
    /// Flat order is derived from the sidebar groups, not duplicated here.
    static var allCases: [SettingsPage] { SettingsSidebar.orderedPages }
}

/// A sidebar group title is presentation-only and never a clickable parent
/// page. Every group heading, including Valora, uses the archived sectionTitle
/// spacing; no extra standalone topSpacing is layered on About.
struct SettingsSidebarGroup: Identifiable {
    let title: String?
    let pages: [SettingsPage]
    var id: String { title ?? pages.map(\.rawValue).joined(separator: "|") }
}

enum SettingsSidebar {
    static let groups: [SettingsSidebarGroup] = [
        SettingsSidebarGroup(title: nil, pages: [.general]),
        SettingsSidebarGroup(title: "刘海屏", pages: [.nowPlaying, .lockScreen, .connectivity, .codexUsage]),
        SettingsSidebarGroup(title: "菜单栏", pages: [.calendar, .systemMonitor]),
        SettingsSidebarGroup(title: "Valora", pages: [.about])
    ]
    static var orderedPages: [SettingsPage] { groups.flatMap(\.pages) }
}

/// Shared native-layout constants. The content scrolls under the 53 pt title
/// mask; starting the first card 13 pt below the title keeps a visible gap
/// without changing the existing window or scroll container.
enum SettingsLayout {
    static let headerHeight: CGFloat = 53
    static let contentTopPadding: CGFloat = 66
    static let titleContentGap: CGFloat = contentTopPadding - headerHeight
}


/// Preserve the existing dictionary, including keys owned by other editors.
@MainActor
final class SettingsDraft: ObservableObject {
    private static let storageKey = "referenceSettingsUI"
    static let changed = Notification.Name("ValoraSettingsDraftChanged")
    static let lockGlassIntensityChanged = Notification.Name("ValoraLockGlassIntensityChanged")
    static func storedValues(in defaults: UserDefaults) -> [String: Any] {
        defaults.dictionary(forKey: storageKey) ?? [:]
    }
    let defaults: UserDefaults
    @Published private var values: [String: Any]
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = Self.storedValues(in: defaults)
    }
    func value<T>(_ key: String, _ fallback: T) -> T { values[key] as? T ?? fallback }
    var snapshot: [String: Any] { values }
    func binding<T>(_ key: String, _ fallback: T) -> Binding<T> {
        Binding(get: { self.value(key, fallback) }, set: {
            self.store($0, forKey: key, notification: Self.changed)
        })
    }

    func reconcileDisplaySelection(in displays: [DisplayDescriptor]) {
        let saved = snapshot["showOnDisplay"] as? String
        let previous = saved ?? snapshot["lockScreenDisplay"] as? String
        guard let key = SettingsDisplayCatalog.preferredKey(previous, in: displays), key != saved else { return }
        binding("showOnDisplay", key).wrappedValue = key
    }

    var lockGlassIntensity: Binding<Double> {
        Binding(get: { LockGlassIntensity.normalized(self.values[LockGlassIntensity.key]) }, set: { value in
            let normalized = LockGlassIntensity.normalized(value)
            self.store(normalized, forKey: LockGlassIntensity.key, notification: Self.lockGlassIntensityChanged)
        })
    }

    private func store<T>(_ value: T, forKey key: String, notification: Notification.Name) {
        // A stale draft must not roll back a newer choice on another page.
        var latest = Self.storedValues(in: defaults)
        if let previous = latest[key] as? NSObject, previous.isEqual(value) {
            if !NSDictionary(dictionary: values).isEqual(to: latest) { values = latest }
            return
        }
        latest[key] = value
        values = latest
        defaults.set(latest, forKey: Self.storageKey)
        NotificationCenter.default.post(name: notification, object: defaults, userInfo: ["key": key])
    }

    enum MenuVisibility: String {
        case monitor = "enableSystemMonitor"
        case application = "showApplicationMenuBarIcon"
    }

    /// Revoke holiday access synchronously. Status items are still changed
    /// on the next main-queue turn, after the settings control commits.
    func observeMenuChanges(refreshHolidays: @escaping @MainActor () -> Void,
                            updateVisibility: @escaping @MainActor (MenuVisibility) -> Void) -> AnyCancellable {
        NotificationCenter.default.publisher(for: Self.changed, object: defaults)
            .compactMap { $0.userInfo?["key"] as? String }
            .filter { $0 == "enableCalendar" || MenuVisibility(rawValue: $0) != nil }
            .handleEvents(receiveOutput: { [weak self] key in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Another editor can commit the switch on this defaults
                    // instance. Sync its value before evaluating any read gate.
                    let current = Self.storedValues(in: self.defaults)
                    if current[key] as? Bool != self.values[key] as? Bool { self.values = current }
                    if key == "enableCalendar" { refreshHolidays() }
                }
            })
            .compactMap(MenuVisibility.init(rawValue:))
            .receive(on: DispatchQueue.main)
            .sink { key in MainActor.assumeIsolated { updateVisibility(key) } }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var page: SettingsPage = .general
    @Published var revealBottom = false
}

import SwiftUI
import AppKit
import ReferenceCore

/// Layout baseline: reference-ui/*.png at 2×; control order from settings-ax.json.
/// This candidate keeps the user-approved native settings surface: flat pages.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: RevivalSettings
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var draft: SettingsDraft
    @ObservedObject var permissions: AppPermissions
    @ObservedObject private var launcherHotKey: LauncherHotKeyController
    private let launcherCatalog: LauncherCatalog
    @Environment(\.controlActiveState) private var active
    @Environment(\.colorScheme) private var colorScheme
    @State private var notice: String? = nil
    @State private var displays = LockDisplayPolicy.availableDisplays()
    private var page: SettingsPage { navigation.page }

    init(model: AppModel, settings: RevivalSettings, navigation: SettingsNavigation,
         draft: SettingsDraft, permissions: AppPermissions = AppPermissions(),
         launcherHotKey: LauncherHotKeyController? = nil, launcherCatalog: LauncherCatalog? = nil) {
        self.model = model
        self.settings = settings
        self.navigation = navigation
        self.draft = draft
        self.permissions = permissions
        self.launcherHotKey = launcherHotKey ?? LauncherHotKeyController(defaults: draft.defaults) {}
        self.launcherCatalog = launcherCatalog ?? LauncherCatalog(defaults: draft.defaults,
                                                                  roots: [])
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 224.5)
                .background(SettingsPalette.windowBackground(colorScheme))
            Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 0.5)
            ZStack(alignment: .top) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            pageContent
                            Color.clear.frame(height: 0).id("settings-bottom")
                        }
                        .padding(.leading, 16).padding(.trailing, page.scrolls ? 18 : 16)
                        // The 1.7.9 scroll view runs under the title area and fades
                        // the last ~22 pt into the window background (S013).
                        .padding(.top, SettingsLayout.contentTopPadding).padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }.background(SettingsScrollBackground())
                        .background(SettingsPalette.contentBackground(colorScheme))
                        .id(page).scrollIndicators(page.scrolls ? .visible : .hidden)
                        .mask(alignment: .top) {
                            VStack(spacing: 0) {
                                LinearGradient(stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .clear, location: 0.53),
                                    .init(color: .black, location: 0.94),
                                    .init(color: .black, location: 1)
                                ], startPoint: .top, endPoint: .bottom).frame(height: SettingsLayout.headerHeight)
                                Color.black
                            }
                        }
                        .onChange(of: navigation.revealBottom) { _, bottom in
                            if bottom { proxy.scrollTo("settings-bottom", anchor: .bottom) }
                        }
                }
                Color(SettingsPalette.windowBackground(colorScheme))
                    .frame(height: SettingsLayout.headerHeight).frame(maxWidth: .infinity, alignment: .top).allowsHitTesting(false)
                HStack(spacing: 8) {
                    SettingsIcon(page: page).opacity(active == .inactive ? 0.5 : 1)
                    Text(page.displayTitle).font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.primary.opacity(active == .inactive ? 0.47 : 1))
                    Spacer()
                }.offset(y: -1.5).padding(.horizontal, 16).frame(height: SettingsLayout.headerHeight).frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SettingsPalette.contentBackground(colorScheme))
        }.frame(width: 620, height: 687).background(SettingsPalette.windowBackground(colorScheme))
            .tint(SettingsPalette.accent).accentColor(SettingsPalette.accent)
            .onChange(of: draft.value("enableNowPlaying", true)) { _, enabled in settings.nowPlayingEnabled = enabled }
            .alert("Valora", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) { notice = nil }
            } message: { Text(notice ?? "") }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                permissions.refresh()
            }
            .onChange(of: permissions.bluetooth) { _, state in
                if state != .authorized, settings.bluetoothEnabled { settings.bluetoothEnabled = false }
            }
            .onChange(of: permissions.loginItem) { _, state in
                // Only an active enable intent may keep the old preference
                // alive while approval is pending. An external status change
                // with no intent must not resurrect a stale on value.
                if state != .enabled, !permissions.loginEnablePending,
                   draft.value("launchAtLogin", false) {
                    draft.binding("launchAtLogin", false).wrappedValue = false
                }
            }
            .onChange(of: permissions.calendar) { _, state in
                if state != .fullAccess, draft.value("enableCalendar", false) {
                    draft.binding("enableCalendar", false).wrappedValue = false
                }
            }
            .onChange(of: permissions.message) { _, message in
                if let message { notice = message }
            }
            .onAppear {
                displays = LockDisplayPolicy.availableDisplays()
                normalizePermissionPreferences()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                displays = LockDisplayPolicy.availableDisplays()
            }
    }

    /// Correct only Valora's own persisted preferences when the corresponding
    /// system authorization is absent and no user intent is pending. This does
    /// not request authorization, alter TCC, or turn a feature on.
    private func normalizePermissionPreferences() {
        if !permissions.bluetoothEnablePending,
           permissions.bluetooth != .authorized,
           settings.bluetoothEnabled {
            settings.bluetoothEnabled = false
        }
        if !permissions.calendarEnablePending,
           permissions.calendar != .fullAccess,
           draft.value("enableCalendar", false) {
            draft.binding("enableCalendar", false).wrappedValue = false
        }
        if !permissions.loginEnablePending,
           permissions.loginItem != .enabled,
           draft.value("launchAtLogin", false) {
            draft.binding("launchAtLogin", false).wrappedValue = false
        }
    }

    private var bluetoothBinding: Binding<Bool> {
        PermissionToggleRouting.make(
            value: $settings.bluetoothEnabled,
            authorized: permissions.bluetooth == .authorized,
            pending: permissions.bluetoothEnablePending,
            begin: { permissions.beginBluetoothEnable { settings.bluetoothEnabled = true } },
            cancel: { permissions.cancelBluetoothEnable() })
    }

    private var calendarBinding: Binding<Bool> {
        let value = draft.binding("enableCalendar", false)
        return PermissionToggleRouting.make(
            value: value,
            authorized: permissions.calendar == .fullAccess,
            pending: permissions.calendarEnablePending,
            begin: { permissions.beginCalendarEnable { value.wrappedValue = true } },
            cancel: { permissions.cancelCalendarEnable() })
    }

    private var loginBinding: Binding<Bool> {
        let value = draft.binding("launchAtLogin", false)
        return PermissionToggleRouting.make(
            value: value,
            authorized: permissions.loginItem == .enabled,
            pending: permissions.loginEnablePending,
            begin: { permissions.beginLoginEnable { value.wrappedValue = true } },
            cancel: { permissions.disableLoginItem() })
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(SettingsSidebar.groups) { group in
                if let title = group.title {
                    sectionTitle(title)
                }
                ForEach(group.pages) { item in
                    navigationRow(item)
                }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.top, SettingsLayout.headerHeight)
            .foregroundStyle(Color.primary.opacity(active == .inactive ? 0.49 : 1))
    }

    /// Archived Alcove section title: secondary 13 pt text with 16 pt top
    /// padding and a 42 pt row. It is a label, not a navigation button.
    private func sectionTitle(_ text: String) -> some View {
        Text(SettingsText.localized(text))
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.primary.opacity(active == .inactive ? 0.28 : 0.45))
            .padding(.horizontal, 8)
            .padding(.top, 16)
            .frame(height: 42, alignment: .center)
    }

    private func navigationRow(_ item: SettingsPage) -> some View {
        Button { navigation.page = item } label: {
            HStack(spacing: 7) {
                SettingsIcon(page: item).opacity(active == .inactive ? 0.8 : 1)
                Text(item.displayTitle).font(.system(size: 13.5))
                Spacer(minLength: 0)
            }.padding(.horizontal, 8).frame(height: 38).contentShape(Rectangle())
                .background(page == item ? SettingsPalette.selectedRow(colorScheme) : .clear, in: RoundedRectangle(cornerRadius: 15))
        }.buttonStyle(.plain)
            .accessibilityLabel(item.displayTitle).accessibilityAddTraits(page == item ? [.isSelected] : [])
    }

    private func toggle(_ title: String, _ key: String, _ initial: Bool = false, symbol: String? = nil) -> some View {
        SettingsToggleRow(title: title, value: draft.binding(key, initial), symbol: symbol)
    }

    private func slider(_ title: String, _ key: String, _ initial: Double, _ range: ClosedRange<Double>,
                        unit: String = "s", decimals: Int = 0, step: Double = 1, ticks: Int = 11) -> some View {
        SettingsSliderRow(title: title, value: draft.binding(key, initial), range: range, step: step, unit: unit, decimals: decimals, ticks: ticks)
    }

    private func choices(_ key: String, _ initial: String, _ options: [(String, String)], style: String = "symbol", height: CGFloat = 38) -> some View {
        SettingsChoices(choices: options.map { option in
            SettingsChoice(title: option.0, symbol: option.1, style: style)
        }, selected: draft.binding(key, initial), tileHeight: height)
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .general: general
        case .launcher: launcherPage
        case .nowPlaying: music
        case .calendar: calendar
        case .lockScreen: lockScreen
        case .connectivity: connectivity
        case .systemMonitor: systemMonitorPage
        case .codexUsage: codexUsagePage
        case .about: aboutPage
        }
    }

    @ViewBuilder private var general: some View {
        SettingsCard {
            SettingsToggleRow(title: "Launch at login",
                              value: loginBinding,
                              blocked: permissions.loginBlocked); SettingsRule()
            SettingsToggleRow(title: "显示菜单栏图标",
                              value: draft.binding("showApplicationMenuBarIcon", true))
        }
        SettingsCard {
            let stored = draft.value("showOnDisplay", SettingsDisplayCatalog.builtIn)
            let target = SettingsDisplayCatalog.target(stored, in: displays)
            let choices = SettingsDisplayCatalog.menuChoices(for: displays)
            if let target {
                let selected = SettingsDisplayCatalog.key(for: target)
                let binding = Binding(get: { selected }, set: { draft.binding("showOnDisplay", selected).wrappedValue = $0 })
                HStack {
                    Text("显示于")
                    Spacer()
                    Image(systemName: SettingsDisplayCatalog.symbol(for: selected))
                    SettingsNativeMenu(value: binding, options: choices.map(\.key)) { key in
                        choices.first { $0.key == key }?.title ?? key
                    }
                }.font(.system(size: 13.5)).padding(.horizontal, 12).frame(height: 41)
                SettingsRule()
                if !LockDisplayPolicy.geometry(for: target).hasPhysicalNotch {
                    SettingsToggleRow(title: "Force simulated notch", value: $settings.forceSimulatedNotch)
                    SettingsRule()
                }
            }
            SettingsToggleRow(title: "Expand on hover", value: $settings.hoverEnabled)
            if settings.hoverEnabled {
                SettingsRule()
                slider("Hover delay", "hoverDelay", 0, 0...1, unit: "s", decimals: 2, step: 0.05, ticks: 5)
            }
        }
    }

    @ViewBuilder private var launcherPage: some View {
        SettingsCard {
            SettingsToggleRow(title: "启用启动台",
                              value: Binding(get: { launcherHotKey.isEnabled }, set: launcherHotKey.setEnabled))
            SettingsRule()
            LauncherShortcutSetting(controller: launcherHotKey)
                .disabled(!launcherHotKey.isEnabled)
            if launcherHotKey.needsInputMonitoring {
                Button("打开输入监控设置…") {
                    _ = CGRequestListenEventAccess()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 9)
            }
        }
        LauncherAliasSettings(catalog: launcherCatalog, enabled: launcherHotKey.isEnabled)
    }

    @ViewBuilder private var lockScreen: some View {
        SettingsCard {
            toggle("Enable Lock Screen", "enableLockScreen", true); SettingsRule()
            toggle("Play sound on lock", "playSoundOnLock", false); SettingsRule()
            toggle("Play sound on unlock", "playSoundOnUnlock", true)
        }
        SettingsCard {
            LockGlassSetting(intensity: draft.lockGlassIntensity)
        }
    }

    private var connectivity: some View {
        SettingsCard {
            SettingsToggleRow(title: "Connectivity", value: bluetoothBinding,
                              symbol: "headphones", blocked: permissions.bluetoothBlocked)
        }
    }

    private var calendar: some View {
        SettingsCard {
            SettingsToggleRow(title: "Calendar", value: calendarBinding,
                              symbol: "calendar.badge.clock",
                              blocked: permissions.calendarBlocked)
        }
    }

    private var systemMonitorPage: some View {
        SettingsCard {
            SettingsToggleRow(title: "系统监控",
                              value: draft.binding("enableSystemMonitor", true),
                              symbol: "chart.bar.xaxis")
        }
    }

    private var codexUsagePage: some View {
        SettingsCard {
            toggle("Codex Usage", "enableCodexUsage")
        }
    }

    @ViewBuilder private var music: some View {
        SettingsCard {
            toggle("Now Playing", "enableNowPlaying", true, symbol: "play.fill"); SettingsRule()
            choices("progressStyle", "Monochrome", [("Monochrome", ""), ("Colored", ""), ("Gradient", "")], style: "progress", height: 36)
        }
        lyricsSettings
    }

    private var lyricsSettings: some View {
        SettingsCard {
            toggle("刘海屏歌词", "showLyrics")
            SettingsRule()
            toggle("Lock screen lyrics", "lockScreenLyrics")
        }
    }

    private var aboutPage: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Valora").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(AppVersion.display)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text("本地构建")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }.padding(.horizontal, 12).padding(.vertical, 12)
        }
    }
}

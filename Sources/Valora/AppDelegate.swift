import AppKit
import SwiftUI
import Combine
import ReferenceCore
import OSLog

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let arguments: [String]
    private enum Phase { case initial, running, terminated }
    private var phase = Phase.initial
    let runtimeDefaults: UserDefaults
    let runtimeSuiteName: String
    let startupMode: AppRuntimeDefaults.StartupMode
    let settings: RevivalSettings
    private(set) var modelWasLoaded = false
    lazy var model: AppModel = {
        let model = AppModel(settings: settings)
        model.openMediaSourceAction = { bundleIdentifier in
            let logger = Logger(subsystem: "com.wangqing.valora", category: "MediaSourceActivation")
            guard let application = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
                .first(where: { !$0.isTerminated }), let url = application.bundleURL else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            logger.notice("Opening running media source: \(bundleIdentifier, privacy: .public)")
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                if let error {
                    logger.error("Media source activation failed: \(error.localizedDescription, privacy: .public)")
                } else {
                    logger.notice("Media source open request completed")
                }
            }
        }
        modelWasLoaded = true
        #if VALORA_LYRICS_EXPERIMENT
        LyricsDiagnostics.shared.bind(model: model)
        #endif
        return model
    }()
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var bluetoothAuthorizationRequester: BluetoothAuthorizationRequester?
    private var menuBarModules: MenuBarModuleController?
    private var coordinator: WindowCoordinator?
    private var services: DesktopServices?
    private var diagnosticTask: Task<Void, Never>?
    #if VALORA_DEVELOPMENT
    var lockCardPreview: LockCardPreviewController?
    #endif
    private var settingsWindow: NSWindow?
    private let settingsNavigation = SettingsNavigation()
    lazy var settingsDraft = SettingsDraft(defaults: runtimeDefaults)
    private var subscriptions = Set<AnyCancellable>()
    private(set) lazy var appPermissions: AppPermissions = {
        #if VALORA_DEVELOPMENT
        if startupMode != .production { return .preview() }
        #endif
        return AppPermissions(
            bluetoothRequest: { [weak self] in self?.requestBluetoothAuthorization() },
            openBluetoothSettings: { AppPermissions.openBluetoothPrivacySettings() },
            loginRegister: { completion in
                do {
                    try LoginItem.set(true)
                    completion(AppPermissions.loginAccess(from: LoginItem.status))
                } catch {
                    completion(.unknown)
                }
            },
            loginUnregister: { completion in
                do {
                    try LoginItem.set(false)
                    completion(AppPermissions.loginAccess(from: LoginItem.status))
                } catch {
                    completion(.unknown)
                }
            },
            openLoginSettings: { AppPermissions.openLoginItemSettings() },
            openCalendarSettings: { AppPermissions.openCalendarPrivacySettings() })
    }()

    init(arguments: [String] = CommandLine.arguments) {
        self.arguments = arguments
        let resolved = AppRuntimeDefaults.resolve(arguments: arguments)
        runtimeDefaults = resolved.defaults
        runtimeSuiteName = resolved.suiteName
        startupMode = AppRuntimeDefaults.startupMode(arguments: arguments)
        settings = RevivalSettings(defaults: resolved.defaults)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard phase == .initial else { return }
        phase = .running
        #if !VALORA_DEVELOPMENT
        // Defence in depth: main.swift rejects development-only flags before
        // AppKit starts. If a future entry point bypasses that gate, fail here
        // instead of continuing with a fake configuration and real services.
        if startupMode != .production {
            fputs("Valora: verification startup modes are development-only\n", stderr)
            exit(2)
        }
        #endif
        settings.$hideFromScreenCapture.removeDuplicates().sink { [weak self] hidden in
            MainActor.assumeIsolated { self?.settingsWindow?.sharingType = hidden ? .none : .readOnly }
        }.store(in: &subscriptions)
        NSApp.setActivationPolicy(.accessory)
        model.showSettingsAction = { [weak self] in self?.showSettings() }
        model.quitAction = { [weak self] in self?.quit() }

        guard startupMode == .production else {
            #if VALORA_DEVELOPMENT
            launchDevelopment()
            #endif
            return
        }
        startProduction()
    }

    /// Shared construction has no side effects. Only a production session
    /// starts the real listeners, timers and quota provider.
    @discardableResult
    func constructControllers() -> DesktopControllers {
        DesktopControllers(model: model, media: MediaController(model),
            audio: AudioOutputController(model),
            bluetooth: ConnectivityController(model, authorizationGate: {
                AppPermissions.currentBluetooth == .authorized
            }))
    }

    func startCoordinator(_ coordinator: WindowCoordinator, trackPointer: Bool) {
        self.coordinator = coordinator
        coordinator.start(trackPointer: trackPointer)
    }

    private func startProduction() {
        let controllers = constructControllers()
        model.lyricsController = LyricsController(model: model, makeProvider: { QQMusicLyricsService() })
        model.lyricsController?.start()

        reconcileDisplaySelection()
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reconcileDisplaySelection()
                }
            }.store(in: &subscriptions)
        let coordinator = WindowCoordinator(model)
        startCoordinator(coordinator, trackPointer: true)

        let actualLogin = LoginItem.isEnabled
        settingsDraft.binding("launchAtLogin", actualLogin).wrappedValue = actualLogin
        setupMenu()
        let lockMusic = LockMusicCoordinator(
            model,
            notchWindowProvider: { [weak coordinator] in coordinator?.lockFallbackPanel },
            notchWindowUpdates: coordinator.activeNotchWindowNumber.eraseToAnyPublisher())
        let session = DesktopServices(controllers: controllers, lockMusic: lockMusic)
        services = session
        session.start()

        if !arguments.contains("--no-settings"),
           runtimeDefaults.object(forKey: "didLaunchValora") == nil || arguments.contains("--settings") {
            runtimeDefaults.set(true, forKey: "didLaunchValora")
            // QA-only: open Settings on a specific page, e.g.
            // `--settings --settings-page "Lock Screen"`.
            if let title = AppRuntimeDefaults.value(after: "--settings-page", arguments: arguments),
               let page = SettingsPage.allCases.first(where: { $0.rawValue == title }) {
                settingsNavigation.page = page
            }
            showSettings()
        }
        if let output = AppRuntimeDefaults.value(after: "--diagnostic", arguments: arguments) {
            writeLiveDiagnostic(to: output)
        }
    }

    /// Read-only production diagnostic. Records flags only; never song text,
    /// artist, album, artwork bytes, player bundle IDs or output device names.
    private func writeLiveDiagnostic(to path: String) {
        diagnosticTask?.cancel()
        diagnosticTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
            guard let self, !Task.isCancelled, self.phase == .running else { return }
            let info = Self.diagnosticFields(model: self.model, panel: self.coordinator?.panel)
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: directory.appendingPathComponent("live-diagnostic.json"))
            }
            NSApp.terminate(nil)
        }
    }

    /// Display reconciliation can leave the desktop without a panel. Report
    /// that state and still complete the diagnostic on its original deadline.
    static func diagnosticFields(model: AppModel, panel: NSWindow?) -> [String: Any] {
        [
            "trackPresent": model.hasTrack,
            "playing": model.playing,
            "canSeek": model.playbackSource.canSeek,
            "canSkip": model.playbackSource.canSkip,
            "canControl": model.playbackSource.canControl,
            "durationValid": MediaProgressState.validDuration(model.duration),
            "elapsedWithinDuration": model.elapsed <= model.duration + 0.001,
            "artworkPresent": model.artwork != nil,
            "musicActivityVisible": model.showsMusicActivity,
            "expanded": model.expanded,
            "presentationPhase": model.presentation.phase.rawValue,
            "hasPhysicalNotch": model.notchGeometry.hasPhysicalNotch,
            "visibleSize": NSStringFromSize(model.visibleSize),
            "nativeNotchSize": NSStringFromSize(model.nativeNotchSize),
            "panelVisible": panel?.isVisible ?? false,
            "panelSharingType": panel?.sharingType.rawValue as Any? ?? NSNull(),
            "outputKind": model.output.kind,
            "outputNamePresent": !model.output.name.isEmpty,
            "canSetVolume": model.output.canSetVolume,
            "canMute": model.output.canMute,
            "sourceIsSystem": model.playbackSource.name == "系统",
            "mediaErrorPresent": model.playbackSource.error != nil,
            "playerCommandSent": false,
            "privateMetadataRecorded": false
        ]
    }

    private func installApplicationStatusItemIfNeeded() {
        if let statusItem {
            statusItem.autosaveName = "Valora.Application"
            statusItem.isVisible = true
            return
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "Valora.Application"
        item.isVisible = true
        item.button?.image = statusBarImage()
        item.button?.imageScaling = .scaleProportionallyDown
        item.button?.imagePosition = .imageOnly
        item.button?.setAccessibilityLabel("Valora")
        let menu = NSMenu()
        menu.delegate = self
        statusMenu = menu
        rebuildStatusMenu(menu)
        item.menu = menu
        statusItem = item
    }

    private func setApplicationStatusItemVisible(_ visible: Bool) {
        if visible { installApplicationStatusItemIfNeeded() }
        else { statusItem?.isVisible = false }
    }

    private func reconcileDisplaySelection() {
        settingsDraft.reconcileDisplaySelection(in: LockDisplayPolicy.availableDisplays())
    }

    private func applyMenuVisibility(_ item: SettingsDraft.MenuVisibility) {
        guard let menuBarModules else { return }
        let visible = settingsDraft.value(item.rawValue, true)
        switch item {
        case .monitor: menuBarModules.setSystemMonitorVisible(visible)
        case .application: setApplicationStatusItemVisible(visible)
        }
    }

    private func refreshCalendarHolidaysAfterSettings() {
        menuBarModules?.refreshCalendarHolidays()
    }

    /// The tilted Listener uses a separate alpha mask tinted by macOS.
    private func statusBarImage() -> NSImage {
        let size = NSSize(width: 22, height: 18)
        let image = NSImage(size: size)
        guard let resources = Bundle.main.resourceURL else { return image }
        for name in ["MenuBarIcon.png", "MenuBarIcon@2x.png", "MenuBarIcon@3x.png"] {
            guard let data = try? Data(contentsOf: resources.appendingPathComponent(name)),
                  let rep = NSBitmapImageRep(data: data) else {
                fputs("Valora: missing menu-bar image representation\n", stderr)
                continue
            }
            rep.size = size
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        return image
    }

    private func setupMenu() {
        guard menuBarModules == nil else { return }
        setApplicationStatusItemVisible(settingsDraft.value("showApplicationMenuBarIcon", true))

        let calendar: CalmonCalendarModel
        if startupMode != .production {
            calendar = CalmonCalendarModel(
                provider: HolidayProvider(authorizationCheck: { false }),
                readGate: { true }, preview: true)
        } else {
            let holidayProvider = HolidayProvider(
                authorizationCheck: { [weak self] in
                    guard let self else { return false }
                    return self.settingsDraft.value("enableCalendar", false)
                        && self.appPermissions.calendar == .fullAccess
                },
                transportFactory: { EventKitHolidayTransport() })
            calendar = CalmonCalendarModel(
                provider: holidayProvider,
                readGate: { [weak self] in
                    guard let self else { return false }
                    return self.settingsDraft.value("enableCalendar", false)
                        && self.appPermissions.calendar == .fullAccess
                })
        }
        let monitor = SystemMonitor()
        menuBarModules = MenuBarModuleController(
            monitor: monitor, calendar: calendar,
            onSettings: { [weak self] in self?.showSettings() },
            onQuit: { [weak self] in self?.quit() })
        applyMenuVisibility(.monitor)
        menuBarModules?.setCalendarVisible(true)
        menuBarModules?.start()
        if startupMode == .production {
            CalendarAuthorizationRefresh.subscribe(appPermissions) { [weak self] in
                self?.refreshCalendarHolidaysAfterSettings()
            }.store(in: &subscriptions)
            settingsDraft.observeMenuChanges(
                refreshHolidays: { [weak self] in self?.refreshCalendarHolidaysAfterSettings() },
                updateVisibility: { [weak self] in self?.applyMenuVisibility($0) }
            ).store(in: &subscriptions)
        }

        let main = NSMenu()
        let applicationItem = NSMenuItem(title: "Valora", action: nil, keyEquivalent: "")
        let applicationMenu = NSMenu()
        applicationMenu.addItem(NSMenuItem(title: "关于 Valora", action: #selector(showAbout), keyEquivalent: ""))
        applicationMenu.addItem(NSMenuItem(title: AppMenuCommands.settingsTitle, action: #selector(showSettings), keyEquivalent: AppMenuCommands.settingsKey))
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(NSMenuItem(title: "隐藏 Valora", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(NSMenuItem(title: AppMenuCommands.quitTitle, action: #selector(quit), keyEquivalent: AppMenuCommands.quitKey))
        for item in applicationMenu.items where item.action != #selector(NSApplication.hide(_:)) { item.target = self }
        applicationItem.submenu = applicationMenu
        main.addItem(applicationItem)
        NSApp.mainMenu = main
    }

    #if VALORA_DEVELOPMENT
    /// Native feature-switch QA entry. It reuses the real status-item/menu
    /// construction but never starts production media services.
    func setupMenuForVerification() { setupMenu() }
    func applyFeatureSettingsForVerification() {
        applyMenuVisibility(.monitor)
        menuBarModules?.setCalendarVisible(true)
        applyMenuVisibility(.application)
    }
    var applicationStatusItemForVerification: NSStatusItem? { statusItem }
    var menuBarModulesForVerification: MenuBarModuleController? { menuBarModules }

    func removeApplicationStatusItemForVerification() { removeApplicationStatusItem() }

    /// QA entry that reuses the exact production application-menu builder.
    /// It does not start media, configure a status item, or dispatch any menu
    /// action; the caller must supply the model fixture.
    @MainActor
    func applicationStatusMenuForVerification() -> NSMenu {
        let menu = NSMenu()
        rebuildStatusMenu(menu)
        return menu
    }
    #endif

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusMenu { rebuildStatusMenu(menu) }
    }

    private func rebuildStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        if model.hasTrack, settings.nowPlayingEnabled {
            let controls: [(String, String, Selector, Bool)] = [
                (model.playing ? "暂停" : "播放", model.playing ? "pause.fill" : "play.fill", #selector(playPause), model.playbackSource.canControl),
                ("上一首", "backward.end.fill", #selector(previous), model.playbackSource.canSkip),
                ("下一首", "forward.end.fill", #selector(next), model.playbackSource.canSkip)
            ]
            for (title, symbol, action, enabled) in controls {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                item.isEnabled = enabled
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        menu.autoenablesItems = false
        let displayItem = NSMenuItem(title: "显示器", action: nil, keyEquivalent: "")
        let displayMenu = NSMenu()
        let displays = LockDisplayPolicy.availableDisplays()
        let preferred = settingsDraft.value("showOnDisplay", "Main display")
        let selected = SettingsDisplayCatalog.target(preferred, in: displays).map(SettingsDisplayCatalog.key(for:))
        let options = SettingsDisplayCatalog.menuChoices(for: displays)
        for entry in options {
            let option = entry.key
            let item = NSMenuItem(title: entry.title, action: #selector(selectDisplay(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = option; item.state = option == selected ? .on : .off
            item.image = NSImage(systemSymbolName: SettingsDisplayCatalog.symbol(for: option), accessibilityDescription: nil)
            displayMenu.addItem(item)
        }
        displayItem.submenu = displayMenu
        menu.addItem(displayItem)
        menu.addItem(.separator())
        let versionItem = NSMenuItem(title: AppMenuCommands.versionText, action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        menu.addItem(NSMenuItem(title: AppMenuCommands.settingsTitle, action: #selector(showSettings), keyEquivalent: AppMenuCommands.settingsKey))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: AppMenuCommands.quitTitle, action: #selector(quit), keyEquivalent: AppMenuCommands.quitKey))
        for item in menu.items { item.target = self }
    }

    @objc private func selectDisplay(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? String else { return }
        settingsDraft.binding("showOnDisplay", "Main display").wrappedValue = selection
    }
    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Valora",
            .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0",
            .version: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        ])
    }
    @objc private func playPause() { model.send(.playPause) }
    @objc private func next() { model.send(.next) }
    @objc private func previous() { model.send(.previous) }
    @objc private func quit() { NSApp.terminate(nil) }


    /// Explicit user gesture from the Connectivity switch. This is the only
    /// path that asks CoreBluetooth for Bluetooth authorization. It never
    /// scans or reads a device; AppPermissions refreshes on completion.
    private func requestBluetoothAuthorization() {
        guard bluetoothAuthorizationRequester == nil else { return }
        let requester = BluetoothAuthorizationRequester()
        bluetoothAuthorizationRequester = requester
        requester.request { [weak self] in
            guard let self, self.phase != .terminated else { return }
            self.bluetoothAuthorizationRequester = nil
            self.appPermissions.refresh()
        }
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(settings:settings,navigation:settingsNavigation,
                                    draft:settingsDraft,permissions:appPermissions)
            let (window, _) = SettingsWindowFactory.make(rootView: view)
            window.center()
            settingsWindow = window
            window.sharingType = settings.hideFromScreenCapture ? .none : .readOnly
            settingsNavigation.$page.sink { [weak window] page in
                MainActor.assumeIsolated { window?.title = page.displayTitle }
            }.store(in: &subscriptions)
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard phase != .terminated else { return }
        phase = .terminated
        diagnosticTask?.cancel()
        diagnosticTask = nil
        subscriptions.removeAll()
        coordinator?.cancelPendingHover()
        if let services {
            services.stop()
            self.services = nil
        } else if modelWasLoaded {
            // Development launches may own injected controllers without a
            // production session. Never load the lazy model just to stop it.
            #if VALORA_DEVELOPMENT
            lockCardPreview?.stop()
            lockCardPreview = nil
            #endif
            model.codexUsage?.stop()
            model.lyricsController?.cancel()
            model.media?.stop()
            model.audio?.stop()
            model.bluetooth?.stop()
        }
        // The lock coordinator has now detached the desktop fallback window.
        coordinator = nil
        menuBarModules?.stop()
        menuBarModules = nil
        removeApplicationStatusItem()
    }

    private func removeApplicationStatusItem() {
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        statusMenu = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

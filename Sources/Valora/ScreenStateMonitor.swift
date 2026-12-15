import AppKit
import CoreGraphics
import Darwin
import ReferenceCore

/// Detects the three General hide conditions.
///
/// 1.7.9 evidence:
/// - GameManager fields: trackedGameBundleIdentifiers / trackedGamePathFragments;
///   the binary contains the four League/Riot bundle IDs.
/// - MissionControlManager.isMissionControlActive: in Mission Control the
///   com.apple.WindowManager process owns full-screen layer>=10 windows.
/// - ScreenManager.isFullscreen: a normal layer-0 window covering the selected
///   display (active fullscreen display detection, changelog 1.6.5).
///
/// The detectors are local reconstructions; they are not claimed to match every
/// private WindowServer branch of 1.7.9.
@MainActor
final class ScreenStateMonitor {
    typealias State = (fullscreen: Bool, missionControl: Bool)
    private let sample: () -> State
    private var timer: Timer?
    private var cancelNotifications: (() -> Void)?
    private var suppressUntil = Date()
    private(set) var isFullscreen = false
    private(set) var isMissionControl = false
    var onStateChange: (() -> Void)?

    private typealias CGSConnection = Int32
    private typealias MainFn = @convention(c) () -> CGSConnection
    private typealias CopyFn = @convention(c) (CGSConnection, Int32, CFArray) -> CFArray?
    private typealias TypeFn = @convention(c) (CGSConnection, UInt64) -> Int32
    private static let skyLight: (main: MainFn?, copy: CopyFn?, type: TypeFn?) = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL) else {
            return (nil, nil, nil)
        }
        return (unsafeBitCast(dlsym(handle, "CGSMainConnectionID"), to: MainFn.self),
                unsafeBitCast(dlsym(handle, "CGSCopySpacesForWindows"), to: CopyFn.self),
                unsafeBitCast(dlsym(handle, "CGSSpaceGetType"), to: TypeFn.self))
    }()

    private static func spaceTypes(for windowID: Int) -> [Int32] {
        guard let main = skyLight.main, let copy = skyLight.copy, let type = skyLight.type else { return [] }
        let connection = main()
        let windows = [NSNumber(value: windowID)] as CFArray
        guard let spaces = copy(connection, 0x7, windows) as? [NSNumber] else { return [] }
        return spaces.map { type(connection, $0.uint64Value) }
    }

    init(sample: @escaping () -> State) {
        self.sample = sample
    }

    func start(application: NotificationCenter = .default,
               workspace: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        stop()
        cancelNotifications = Self.observeNotifications(application: application, workspace: workspace) { [weak self] name in
            guard let self else { return }
            if name == NSWorkspace.didWakeNotification {
                // ScreenManager.hasRecentlySleptOrWoke: suppress false positives
                // while the desktop/space state settles after wake.
                suppressUntil = Date().addingTimeInterval(2)
            }
            refresh()
        }
        let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        cancelNotifications?()
        cancelNotifications = nil
    }

    isolated deinit { stop() }

    static func observeNotifications(application: NotificationCenter = .default,
                                     workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
                                     onEvent: @escaping @MainActor @Sendable (Notification.Name) -> Void) -> () -> Void {
        let notifications: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.didActivateApplicationNotification),
            (workspace, NSWorkspace.activeSpaceDidChangeNotification),
            (workspace, NSWorkspace.didWakeNotification),
            (application, NSApplication.didChangeScreenParametersNotification)
        ]
        let observers = notifications.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onEvent(name) }
            })
        }
        return {
            for (center, observer) in observers { center.removeObserver(observer) }
        }
    }

    func refresh() {
        guard Date() >= suppressUntil else { return }
        let state = sample()
        if state.fullscreen != isFullscreen || state.missionControl != isMissionControl {
            isFullscreen = state.fullscreen; isMissionControl = state.missionControl
            onStateChange?()
        }
    }

    static func monitoredScreens<Screen>(_ selection: String, in screens: [Screen],
                                          describe: (Screen) -> DisplayDescriptor) -> [Screen] {
        // This monitor falls back to the first screen even when none is active.
        // With one screen every preference and the fallback choose the same one.
        guard screens.count > 1 else { return screens }
        let selected = SettingsDisplayCatalog.selectedScreens(selection, in: screens, describe: describe)
        return selected.isEmpty ? Array(screens.prefix(1)) : selected
    }

    static func currentState(selection: String) -> State {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) else { return (false, false) }
        let screenList = monitoredScreens(selection, in: NSScreen.screens, describe: DisplayDescriptor.init(screen:))
        let displayBounds = screenList.compactMap { screen -> CGRect? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(number.uint32Value)
        }
        // Keep the WindowServer collection in Foundation. Only bridge individual
        // fields for layers that can affect one of the two detectors.
        return evaluate(windows: windows as NSArray, displays: displayBounds,
                        ourPID: Int(ProcessInfo.processInfo.processIdentifier),
                        processIdentifier: { bundle in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first.map { Int($0.processIdentifier) }
        }, spaceTypes: Self.spaceTypes(for:))
    }

    static func evaluate<Windows: Sequence>(windows: Windows, displays: [CGRect], ourPID: Int,
                                            processIdentifier: (String) -> Int?, spaceTypes: (Int) -> [Int32]) -> State {
        guard !displays.isEmpty else { return (false, false) }
        // These lookups can synchronously contact Launch Services. Resolve each
        // at most once in this snapshot, including a missing process after relaunch.
        lazy var dockPID = processIdentifier("com.apple.dock")
        lazy var windowManagerPID = processIdentifier("com.apple.WindowManager")

        func bounds(_ window: NSDictionary) -> CGRect? {
            guard let dictionary = window[kCGWindowBounds] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: dictionary as CFDictionary)
        }
        func matchesDisplaySize(_ rect: CGRect) -> Bool {
            displays.contains { display in
                abs(rect.width - display.width) <= 2 && abs(rect.height - display.height) <= 2
            }
        }

        var fullscreen = false
        var missionControl = false
        for case let window as NSDictionary in windows {
            let layer = window[kCGWindowLayer] as? Int ?? 0
            if layer == 0 && !fullscreen {
                guard let pid = window[kCGWindowOwnerPID] as? Int, pid != ourPID,
                      let number = window[kCGWindowNumber] as? Int else { continue }
                let owner = window[kCGWindowOwnerName] as? String ?? ""
                guard owner != "Window Server", owner != "WindowManager", let rect = bounds(window) else { continue }
                let intersects = displays.contains { display in
                    let intersection = rect.intersection(display)
                    return !intersection.isNull && intersection.width >= display.width * 0.9 && intersection.height >= display.height * 0.8
                }
                guard intersects else { continue }
                let types = spaceTypes(number)
                // Fallback if SkyLight changes: an exactly display-sized window.
                guard types.contains(4) || (types.isEmpty && matchesDisplaySize(rect)) else { continue }
                fullscreen = pid != dockPID && pid != windowManagerPID
            } else if layer >= 10 && !missionControl {
                guard let pid = window[kCGWindowOwnerPID] as? Int,
                      let rect = bounds(window), matchesDisplaySize(rect) else { continue }
                missionControl = pid == windowManagerPID
            }
            if fullscreen && missionControl { break }
        }
        return (fullscreen, missionControl)
    }

}

import AppKit
import OSLog

@MainActor
final class ApplicationLauncherController: NSObject, NSWindowDelegate {
    private let catalog: LauncherCatalog
    private let enabledActions: (LauncherApplication) -> Set<LauncherAction>
    private let performAction: (LauncherAction, LauncherApplication) async throws -> Void
    private let presentPanel: (NSPanel) -> Void
    private var panel: LauncherPanel?
    private var content: LauncherPanelContent?
    private var refreshTask: Task<Void, Never>?
    private var openingApplications: Set<URL> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var draggedAnchors: [CGDirectDisplayID: NSPoint] = [:]

    var hideFromScreenCapture = false {
        didSet {
            panel?.sharingType = hideFromScreenCapture ? .none : .readOnly
        }
    }

    convenience init(catalog: LauncherCatalog) {
        let actions = LauncherApplicationActions()
        self.init(catalog: catalog, enabledActions: actions.enabledActions(for:), performAction: actions.perform(_:for:))
    }

    init(catalog: LauncherCatalog,
         presentPanel: @escaping (NSPanel) -> Void = { $0.makeKeyAndOrderFront(nil) },
         enabledActions: @escaping (LauncherApplication) -> Set<LauncherAction>,
         performAction: @escaping (LauncherAction, LauncherApplication) async throws -> Void) {
        self.catalog = catalog
        self.presentPanel = presentPanel
        self.enabledActions = enabledActions
        self.performAction = performAction
    }

    func toggle() {
        if let panel {
            if let content, content.isPinned, !panel.isKeyWindow || !content.hasInputFocus {
                presentPanel(panel)
                content.focusInput()
            } else {
                dismiss()
            }
            return
        }
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let frame = frame(on: screen)
        let panel = LauncherPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isMovable = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.title = "启动台"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.animationBehavior = .none
        panel.sharingType = hideFromScreenCapture ? .none : .readOnly
        panel.delegate = self

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        panel.contentView = container
        let content = LauncherPanelContent(catalog: catalog, enabledActions: enabledActions)
        content.frame = container.bounds
        container.addSubview(content)
        panel.launcherContent = content
        panel.didDrag = { [weak self, weak panel] in
            guard let self, let panel, let screen = panel.screen,
                  let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
            draggedAnchors[display.uint32Value] = NSPoint(x: panel.frame.midX, y: panel.frame.maxY)
        }
        content.onDismiss = { [weak self, weak content] in
            guard let self, let content, self.content === content else { return }
            self.dismiss()
        }
        content.onAction = { [weak self, weak content] action, app in
            guard let self, let content, self.content === content else { return }
            self.perform(action, for: app)
        }
        content.onMenuDidClose = { [weak self, weak panel] in
            DispatchQueue.main.async {
                guard let self, let panel, self.panel === panel else { return }
                if panel.isKeyWindow { self.content?.focusInput() }
                else if self.content?.isPinned != true { self.dismiss() }
            }
        }
        content.onPinChange = { [weak self, weak panel] _ in
            guard let self, let panel, self.panel === panel else { return }
            if !panel.isKeyWindow { self.presentPanel(panel) }
            guard let content = self.content else { return }
            content.focusInput()
            // NSButton sends its action inside mouse tracking. Restore the blink when
            // that event has finished and only if the editor still owns the keyboard.
            DispatchQueue.main.async { [weak content] in content?.refreshInsertionPoint() }
        }
        panel.editSelectedAlias = { [weak content] in content?.editSelectedAlias() ?? false }
        self.panel = panel
        self.content = content
        panel.initialFirstResponder = content.input
        observeSession()
        // A nonactivating key panel borrows keyboard focus. Ordering it out
        // returns focus through AppKit, including the previous text editor.
        presentPanel(panel)
        content.focusInput()
        refreshTask = Task { [weak self, weak content, catalog] in
            await catalog.refresh()
            guard !Task.isCancelled, let self, let content, self.content === content else { return }
            content.catalogDidRefresh()
            self.refreshTask = nil
        }
    }

    func dismiss() {
        refreshTask?.cancel()
        refreshTask = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        let panel = self.panel
        self.panel = nil
        content = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.close()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        content?.rememberInputSelection()
        guard content?.isTrackingActionMenu != true, content?.isPinned != true else { return }
        dismiss()
    }

    private func frame(on screen: NSScreen) -> NSRect {
        let bounds = screen.visibleFrame
        let original = TinycastPalettePlacement.frame(in: bounds)
        guard let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let anchor = draggedAnchors[display.uint32Value] else { return original }
        return TinycastPalettePlacement.frame(size: original.size, under: anchor, in: bounds)
    }

    private func perform(_ action: LauncherAction, for app: LauncherApplication) {
        let query = action == .open ? content?.input.stringValue ?? "" : ""
        if action == .showInfo || content?.isPinned != true { dismiss() }
        else { content?.rememberInputSelection() }
        if action == .open, !openingApplications.insert(app.url).inserted { return }
        if content?.isPinned == true, let panel, panel.isVisible, panel.isKeyWindow {
            switch action {
            case .open, .revealInFinder, .restart:
                // A nonactivating panel may still hold keyboard focus borrowed from the *already
                // frontmost* app. Opening that app again does not trigger a new activation.
                // Order out to return the focus token, then show this same panel without taking it.
                panel.orderOut(nil)
                panel.orderFrontRegardless()
            default: break
            }
        }
        // Launch Services may take time to start a cold application. Its
        // completion must never own the lifetime of a later launcher window.
        Task { [weak self, performAction] in
            defer {
                if action == .open { self?.openingApplications.remove(app.url) }
                if (action == .quit || action == .restart), let id = app.bundleIdentifier {
                    self?.content?.runningStateDidChange(for: id)
                }
            }
            do {
                try await performAction(action, app)
                if action == .open || action == .restart { self?.catalog.didOpenApplication(app, for: query) }
            } catch {
                Logger(subsystem: "com.wangqing.valora", category: "Launcher")
                    .error("Application action failed: \(error.localizedDescription, privacy: .private)")
                NSSound.beep()
            }
        }
    }

    private func observeSession() {
        let workspace = NSWorkspace.shared.notificationCenter
        let events: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (workspace, NSWorkspace.screensDidSleepNotification),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked"))
        ]
        observers = events.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            })
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let id = app?.bundleIdentifier else { return }
                MainActor.assumeIsolated { self?.content?.runningStateDidChange(for: id) }
            }
            observers.append((workspace, token))
        }
    }
}

private final class LauncherPanel: NSPanel {
    private struct HeaderPress {
        let pointer: NSPoint
        let origin: NSPoint
        let click: () -> Void
        var moved = false
    }
    private var headerPress: HeaderPress?
    weak var launcherContent: LauncherPanelContent?
    var didDrag: (() -> Void)?
    var editSelectedAlias: (() -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func becomeKey() {
        super.becomeKey()
        launcherContent?.focusInput()
    }

    override func sendEvent(_ event: NSEvent) {
        // Intercept the trailing space before the AppKit field editor starts tracking a text selection.
        switch event.type {
        case .leftMouseDown:
            headerPress = nil
            if event.clickCount <= 1, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
               let click = launcherContent?.clickForPossibleWindowDrag(at: event.locationInWindow) {
                if !isKeyWindow { makeKey() }
                if launcherContent?.isPinned == true { launcherContent?.focusInput() }
                headerPress = HeaderPress(pointer: convertPoint(toScreen: event.locationInWindow), origin: frame.origin,
                                          click: click)
                return
            }
        case .leftMouseDragged, .leftMouseUp:
            if var press = headerPress {
                let pointer = convertPoint(toScreen: event.locationInWindow)
                let dx = pointer.x - press.pointer.x
                let dy = pointer.y - press.pointer.y
                if press.moved || dx * dx + dy * dy >= 9 {
                    press.moved = true
                    let origin = NSPoint(x: press.origin.x + dx, y: press.origin.y + dy)
                    if frame.origin != origin {
                        setFrameOrigin(origin)
                        didDrag?()
                    }
                }
                if event.type == .leftMouseUp {
                    headerPress = nil
                    if !press.moved { press.click() }
                } else {
                    headerPress = press
                }
                return
            }
        default: break
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Valora is a menu-bar app without a global Edit menu. Route standard
        // editing shortcuts directly to this panel's active field editor.
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard let editor = firstResponder as? NSTextView, !editor.hasMarkedText() else {
            return super.performKeyEquivalent(with: event)
        }
        switch (modifiers, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "e") where editSelectedAlias?() == true: break
        case (.command, "a"): editor.selectAll(nil)
        case (.command, "c"): editor.copy(nil)
        case (.command, "v"): editor.pasteAsPlainText(nil)
        case (.command, "x"): editor.cut(nil)
        case (.command, "z"): editor.undoManager?.undo()
        case ([.command, .shift], "z"): editor.undoManager?.redo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

extension TinycastPalettePlacement {
    static func frame(size: NSSize, under anchor: NSPoint, in bounds: NSRect) -> NSRect {
        let margin = bounds.insetBy(dx: 12, dy: 12)
        let x = min(max((anchor.x - size.width / 2).rounded(), margin.minX), margin.maxX - size.width)
        let y = min(max((anchor.y - size.height).rounded(), margin.minY), margin.maxY - size.height)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }
}

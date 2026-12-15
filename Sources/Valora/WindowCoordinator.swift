import AppKit
import SwiftUI
import Combine
import ReferenceCore

/// Display geometry used by the coordinator. Production maps NSScreen; tests
/// inject frames (including negative origins) without a physical display.
struct DisplayDescriptor: Equatable, Sendable {
    let id: String
    let name: String
    let frame: CGRect
    let safeAreaTop: CGFloat
    let auxiliaryLeftWidth: CGFloat?
    let auxiliaryRightWidth: CGFloat?
    let menuBarHeight: CGFloat
    let isBuiltIn: Bool
    let isActive: Bool

    init(id: String, name: String, frame: CGRect, safeAreaTop: CGFloat,
         auxiliaryLeftWidth: CGFloat?, auxiliaryRightWidth: CGFloat?,
         menuBarHeight: CGFloat, isBuiltIn: Bool = false, isActive: Bool = true) {
        self.id = id; self.name = name; self.frame = frame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryLeftWidth = auxiliaryLeftWidth
        self.auxiliaryRightWidth = auxiliaryRightWidth
        self.menuBarHeight = menuBarHeight
        self.isBuiltIn = isBuiltIn
        self.isActive = isActive
    }

    init(screen: NSScreen) {
        let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        id = number.map(String.init) ?? screen.localizedName + "|" + NSStringFromRect(screen.frame)
        name = screen.localizedName
        frame = screen.frame
        safeAreaTop = screen.safeAreaInsets.top
        auxiliaryLeftWidth = screen.auxiliaryTopLeftArea?.width
        auxiliaryRightWidth = screen.auxiliaryTopRightArea?.width
        menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
        isBuiltIn = number.map { CGDisplayIsBuiltin($0) != 0 } ?? false
        isActive = number.map { CGDisplayIsOnline($0) != 0 && CGDisplayIsActive($0) != 0 } ?? true
    }
}

/// One NSPanel per enabled display. Media content is shared; geometry, pointer,
/// hover and panel ownership are per screen. Only the active screen renders the
/// dynamic player surface; passive screens stay compact but remain interactive.
@MainActor
final class WindowCoordinator: TrackChangeReceiving {
    unowned let model: AppModel
    private let displayProvider: () -> [DisplayDescriptor]
    private let pointerLocationProvider: () -> NSPoint
    private(set) var panel: NotchPanel!
    private var panels: [DesktopSurface] = []
    private var active: DesktopSurface!
    private var applicationObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var subscriptions = Set<AnyCancellable>()
    private var screenStateMonitor: ScreenStateMonitor?
    /// Current active notch panel number is published for the lock coordinator;
    /// screen reconciliation/activation can replace the panel after startup.
    let activeNotchWindowNumber = CurrentValueSubject<Int?, Never>(nil)

    init(_ model: AppModel, displayProvider: (() -> [DisplayDescriptor])? = nil,
         pointerLocationProvider: @escaping () -> NSPoint = { NSEvent.mouseLocation }) {
        self.model = model
        self.displayProvider = displayProvider ?? { NSScreen.screens.map(DisplayDescriptor.init(screen:)) }
        self.pointerLocationProvider = pointerLocationProvider
    }

    func start(trackPointer: Bool = true) {
        guard screenStateMonitor == nil else { return }
        model.trackChangeReceiver = self
        let monitor = ScreenStateMonitor { [weak self] in
            guard let self else { return (false, false) }
            return ScreenStateMonitor.currentState(selection: self.model.settings.selectedDisplay)
        }
        // The first synchronous scan can already detect a hidden desktop.
        screenStateMonitor = monitor
        monitor.onStateChange = { [weak self] in self?.applyScreenState() }
        monitor.start()

        place()
        applyScreenState()
        if trackPointer {
            model.playbackSource.frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
            applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { [weak self] event in
                let bundle = (event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.model.playbackSource.frontmostBundleIdentifier = bundle
                    self.musicVisibilityChanged()
                }
            }
        }
        screenObserver = NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        Publishers.MergeMany(
            model.$playing.map { _ in () }.eraseToAnyPublisher(),
            model.$title.map { _ in () }.eraseToAnyPublisher(),
            model.$artist.map { _ in () }.eraseToAnyPublisher(),
            model.$album.map { _ in () }.eraseToAnyPublisher()
        ).sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.model.presenter.mediaStateChanged() }
            }
        }.store(in: &subscriptions)
        model.$mediaIdle.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }.store(in: &subscriptions)
        model.connection.$toast.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }.store(in: &subscriptions)
        model.settings.$musicPreferences.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.musicVisibilityChanged() }
            }
        }.store(in: &subscriptions)
        model.settings.$nowPlayingEnabled.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.musicVisibilityChanged() }
            }
        }.store(in: &subscriptions)
        model.playbackSource.$frontmostBundleIdentifier.combineLatest(model.playbackSource.$bundleIdentifier).sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.musicVisibilityChanged() }
            }
        }.store(in: &subscriptions)
        model.settings.$showNotch.sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }.store(in: &subscriptions)
        // place() already used both initial display preferences. Replaying
        // either on the next turn resets a first click or pending hover.
        model.settings.$forceSimulatedNotch.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.place() }
            }
        }.store(in: &subscriptions)
        model.settings.$hideWhenIdle.sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }.store(in: &subscriptions)
        model.settings.$hideFromScreenCapture.removeDuplicates().sink { [weak self] hidden in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for record in self.panels {
                        record.panel.sharingType = hidden ? .none : .readOnly
                    }
                    self.updateVisibility()
                }
            }
        }.store(in: &subscriptions)
        model.settings.$selectedDisplay.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.place() }
            }
        }.store(in: &subscriptions)
        // The initial pair was applied above. A real preference change still
        // resamples the current desktop before applying the new hide policy.
        model.settings.$hideWhileInFullscreen.combineLatest(model.settings.$hideWhileInMissionControl)
            .dropFirst().sink { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.screenStateMonitor?.refresh()
                        self.applyScreenState()
                    }
                }
            }.store(in: &subscriptions)
        Publishers.MergeMany(
            model.settings.$hoverEnabled.map { _ in () }.eraseToAnyPublisher(),
            model.settings.$hoverDelay.map { _ in () }.eraseToAnyPublisher()
        ).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelPendingHover() }
        }.store(in: &subscriptions)
        model.$presentation.sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }.store(in: &subscriptions)
        model.$title.sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }.store(in: &subscriptions)
        Publishers.MergeMany(
            model.lockScreen.$isSessionLocked.map { _ in () }.eraseToAnyPublisher(),
            model.lockScreen.$indicator.map { _ in () }.eraseToAnyPublisher(),
            model.lockScreen.$notchMounted.map { _ in () }.eraseToAnyPublisher(),
            model.lockScreen.$overlayReady.map { _ in () }.eraseToAnyPublisher()
        ).sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }.store(in: &subscriptions)
    }

    private func musicVisibilityChanged() {
        model.presenter.musicVisibilityChanged()
        if !model.settings.nowPlayingEnabled && !model.expandedShowsMonitor {
            model.presenter.resetForScreenChange()
        }
        updateVisibility()
    }

    private func applyScreenState() {
        guard let monitor = screenStateMonitor else { return }
        // Game hiding is fixed off in this product slice; the detection chain is
        // gone, so only fullscreen and Mission Control can hide the surface.
        let hidden = (monitor.isFullscreen && model.settings.hideWhileInFullscreen)
            || (monitor.isMissionControl && model.settings.hideWhileInMissionControl)
        let wasHidden = model.screenHidden
        if hidden != model.screenHidden { model.screenHidden = hidden }
        if hidden && !wasHidden {
            cancelPendingHover()
            model.presenter.resetForScreenChange()
        }
        updateVisibility()
    }

    // MARK: - Panels and screens

    private func makeSurface(_ layout: NotchDisplayLayout) -> DesktopSurface {
        DesktopSurface(layout: layout, model: model, trackingSize: { self.trackingSize(for: $0) },
            onBoundary: { [weak self] in
                guard let self else { return }
                self.trackMouse(at: self.pointerLocationProvider())
            },
            onClick: { [weak self] surface, point in self?.recoverClick(on: surface, at: point) },
            onMove: { [weak self] window in
                guard let self, let record = self.panels.first(where: { $0.panel === window }) else { return }
                self.anchorPanelTop(record)
            })
    }

    private func trackingSize(for record: DesktopSurface) -> CGSize {
        if record === active {
            if model.expanded || model.presentation.phase != .collapsed {
                let visible = model.visibleSize
                let expanded = model.expandedSize
                return CGSize(width: max(visible.width, expanded.width),
                              height: max(visible.height, expanded.height))
            }
            return model.visibleSize
        }
        return PresentationMetrics.stationarySize(
            geometry: record.geometry,
            simulated: model.settings.forceSimulatedNotch,
            expanded: .none, hasOutput: false, notification: .none,
            liveActivity: model.showsMusicActivity ? .playing : .none,
            quickPeek: .none, tuning: .zero)
    }

    /// Reassert the panel's screen-top edge after ordering, when WindowServer
    /// may have applied a menu-bar/safe-area constraint during a login Space
    /// handoff. This is event-driven, not a repeating order-front timer.
    private func anchorPanelTop(_ record: DesktopSurface) {
        let before = record.panel.frame
        record.anchor()
        recordDiagnostic(record, reason: "anchor", panelBefore: before)
    }

    private func recordDiagnostic(_ record: DesktopSurface, reason: String, panelBefore: CGRect? = nil) {
        guard NotchWindowDiagnostic.shared.isEnabled else { return }
        let host = record.host
        host.layoutSubtreeIfNeeded()
        let hostTop = NotchDiagnosticCoordinate.hostTop(bounds: host.bounds, isFlipped: host.isFlipped)
        let point = host.convert(NSPoint(x: host.bounds.midX, y: hostTop), to: nil)
        let phase = model.lockScreen.indicator.phase
        NotchWindowDiagnostic.shared.record(
            role: "primary",
            reason: reason,
            phase: String(describing: phase),
            displayID: record.id,
            screenFrame: record.display.frame,
            safeAreaTop: record.display.safeAreaTop,
            menuBarHeight: record.display.menuBarHeight,
            auxLeftWidth: record.display.auxiliaryLeftWidth,
            auxRightWidth: record.display.auxiliaryRightWidth,
            forceSimulated: model.settings.forceSimulatedNotch,
            hasPhysicalNotch: model.notchGeometry.hasPhysicalNotch,
            compact: model.notchGeometry.compact,
            visibleSize: model.visibleSize,
            contourTopInset: model.contour.topInset,
            panelBefore: panelBefore ?? record.panel.frame,
            panelAfter: record.panel.frame,
            hostFrame: host.frame,
            hostBounds: host.bounds,
            hostSafeArea: host.safeAreaInsets,
            hostTop: hostTop,
            contentTopScreen: record.panel.convertPoint(toScreen: point),
            visible: record.panel.isVisible,
            sessionLocked: model.lockScreen.isSessionLocked,
            notchMounted: model.lockScreen.notchMounted,
            windowNumber: record.panel.windowNumber)
    }

    private func place() {
        let selected = LockDisplayPolicy.targets(from: displayProvider(), preference: model.settings.selectedDisplay)
        let wanted = Set(selected.map(\.id))
        var kept: [DesktopSurface] = []
        for record in panels {
            if wanted.contains(record.id) {
                kept.append(record)
            } else {
                record.close()
            }
        }
        panels = kept
        for display in selected {
            let id = display.id
            let layout = NotchDisplayLayout(display: display, simulated: model.settings.forceSimulatedNotch)
            if let record = panels.first(where: { $0.id == id }) {
                record.reposition(layout) { trackingSize(for: record) }
            } else {
                panels.append(makeSurface(layout))
            }
        }
        model.allowsMultiDisplayDynamic = model.settings.selectedDisplay == "All displays" && panels.count > 1
        model.inlineLyricsDisplayEligible = panels.count == 1
            && panels.first?.geometry.hasPhysicalNotch == false
        if panels.isEmpty {
            active = nil
            panel = nil
            activeNotchWindowNumber.send(nil)
            return
        }
        let previousID = active?.id
        active = panels.first(where: { $0.id == previousID }) ?? panels.first
        model.notchGeometry = active.geometry
        panel = active.panel
        activeNotchWindowNumber.send(panel.windowNumber)
        cancelPendingHover()
        for record in panels {
            record.pointerInside = false
        }
        model.presenter.resetForScreenChange()
        renderPanels()
        updateVisibility()
    }

    private func renderPanels() {
        guard let active else { return }
        model.notchGeometry = active.geometry
        panel = active.panel
        activeNotchWindowNumber.send(panel.windowNumber)
        for record in panels {
            let isActive = record === active
            let root = NotchView(model:model, settings:model.settings,
                                 compactOnly:!isActive,
                                 geometryOverride:isActive ? nil : record.geometry,
                                 allowsDynamic:isActive,
                                 onActivate: isActive ? nil : { [weak self, weak record] in
                                     guard let self, let record else { return }
                                     self.activate(record)
                                 })
            record.host.rootView = root
        }
    }

    private func activate(_ record: DesktopSurface) {
        guard record !== active, !model.pointerInteractionActive else { return }
        cancelPendingHover()
        if let old = active {
            old.pointerInside = false
            old.pendingHover?.cancel(); old.pendingHover = nil
        }
        if model.expanded || model.presentation.phase != .collapsed {
            model.presenter.collapse()
        }
        model.presenter.cancelPeek()
        active = record
        model.notchGeometry = record.geometry
        panel = record.panel
        activeNotchWindowNumber.send(panel.windowNumber)
        renderPanels()
        updateVisibility()
        if record.pointerInside, model.settings.hoverEnabled, !model.expanded {
            scheduleHover(record)
        }
    }

    private func updateVisibility() {
        guard !panels.isEmpty else {
            clearPointerOwnership()
            if model.notchSurfaceOnScreen { model.notchSurfaceOnScreen = false }
            return
        }
        let lockVisible = model.showsLockActivity
        // During the lock-collapse stage the ordinary surface remains visible
        // while it animates closed. Hiding here would make the notch disappear
        // and reappear, which is the observed "pull down then return" defect.
        let visible = !model.screenHidden && model.settings.showNotch
            && (!model.lockScreen.isSessionLocked || lockVisible || model.isLockTransitioning
                || model.isLockNeutralGeometry)
            && (!model.settings.hideWhenIdle || model.showsMusicActivity
                || model.expanded || model.connection.toast != nil || lockVisible
                || model.isLockTransitioning || model.isLockNeutralGeometry)
        // Continuous content (compact lyrics timeline, waveform) checks this to
        // avoid animating an ordered-out panel. Published only on change so it
        // never becomes a per-refresh invalidation source itself.
        if model.notchSurfaceOnScreen != visible { model.notchSurfaceOnScreen = visible }
        let filterLockPanels = model.lockScreen.isSessionLocked && model.lockScreen.notchMounted && model.lockScreen.indicator.phase != .locking
        let lockTarget = filterLockPanels ? lockTargetDisplay()?.id : nil
        // The expanded flag clears at the start of collapse. Keep the full
        // window through the last frame and throughout the lock handoff.
        let fullCanvas = model.presentation.phase != .collapsed || model.lockScreen.isSessionLocked
            || model.isLockStage || model.isLockNeutralGeometry
        for record in panels {
            let sharingType: NSWindow.SharingType = model.settings.hideFromScreenCapture ? .none : .readOnly
            if record.panel.sharingType != sharingType { record.panel.sharingType = sharingType }
            if filterLockPanels, record.id != lockTarget {
                record.orderOut(clearPointer: false)
                continue
            }
            // The dedicated lock overlay owns the surface until it hands
            // back to the desktop after the neutral stage.
            if model.lockScreen.overlayReady && model.lockScreen.isSessionLocked {
                record.orderOut(clearPointer: true)
                continue
            }
            if visible {
                record.orderFront(fullCanvas: fullCanvas) { trackingSize(for: record) }
                anchorPanelTop(record)
                if record === active { recordDiagnostic(record, reason: "visibility") }
            } else {
                record.orderOut(clearPointer: true)
            }
        }
        if !visible || model.lockScreen.isSessionLocked {
            clearPointerOwnership()
        } else {
            syncHoverExitTracking()
        }
    }

    // MARK: - Pointer / hover

    private func containsMouse(_ record: DesktopSurface, point: NSPoint) -> Bool {
        record.contains(point) {
            if record === active { return (model.visibleLayout, model.hoverScale) }
            let size = trackingSize(for: record)
            let contour = NotchContour.stationary(
                geometry: record.geometry, simulated: model.settings.forceSimulatedNotch,
                expanded: false, expandedCorners: false, active: model.showsMusicActivity,
                visibleHeight: size.height)
            return (NotchSurfaceLayout(size: size, contour: contour), CGSize(width: 1, height: 1))
        }
    }

    #if VALORA_DEVELOPMENT
    static func containsMouse(point: CGPoint, panelFrame: CGRect, size: CGSize,
                              contour: NotchContour, scale: CGSize) -> Bool {
        DesktopHitRegion.uncachedContains(point, in: panelFrame, size: size, contour: contour, scale: scale)
    }

    static func containsMouse(localPoint: CGPoint, size: CGSize, contour: NotchContour) -> Bool {
        DesktopHitRegion.uncachedContains(localPoint, size: size, contour: contour)
    }
    #endif

    private static let pointerUpdateInterval: TimeInterval = 1.0 / 120.0
    /// Hover-only fallback: sensor/panel exit events can be lost when the
    /// interactive 624x320 canvas takes ownership. Read the current position
    /// only while a panel owns the pointer, at the existing 120Hz processing
    /// cadence. Outside the notch there is no timer or global event monitor;
    /// the small tracking-area sensor remains responsible for re-entry.
    private var hoverExitTimer: Timer?

    /// Idempotent window-state write used by the per-event pointer path: read
    /// the window's live `ignoresMouseEvents` and assign only when it would
    /// actually change, so repeated mouse moves no longer re-issue identical
    /// `SLSSetWindowEventMask` calls. There is no cached shadow value — paths
    /// outside this helper may assign directly, and the next event reads the
    /// real property again and corrects it if needed.
    @discardableResult
    static func setIgnoresMouseEvents(of panel: NSPanel, _ value: Bool) -> Bool {
        if panel.ignoresMouseEvents == value {
            #if VALORA_DEVELOPMENT
            PointerStateDiagnostics.recordSkipped()
            #endif
            return false
        }
        panel.ignoresMouseEvents = value
        #if VALORA_DEVELOPMENT
        PointerStateDiagnostics.recordAssignment()
        #endif
        return true
    }

    private func syncHoverExitTracking() {
        let needed = panels.contains { $0.pointerInside }
        guard needed else { stopHoverExitTracking(); return }
        guard hoverExitTimer == nil else { return }
        let timer = Timer(timeInterval: Self.pointerUpdateInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHoverExit() }
        }
        // Common modes retain the existing drag/menu-tracking responsiveness.
        RunLoop.main.add(timer, forMode: .common)
        hoverExitTimer = timer
    }

    private func checkHoverExit() {
        guard panels.contains(where: { $0.pointerInside }) else {
            stopHoverExitTracking()
            return
        }
        // Keep the timer armed. The first tick after a drag must see the live
        // pointer, but trackMouse ignores every sample while dragging.
        guard !model.pointerInteractionActive else { return }
        trackMouse(at: pointerLocationProvider())
    }

    private func stopHoverExitTracking() {
        hoverExitTimer?.invalidate()
        hoverExitTimer = nil
    }

    private func clearPointerOwnership() {
        for record in panels {
            record.pointerInside = false
            cancelPendingHover(record)
            record.resetMouseEvents(ignoring: true)
        }
        stopHoverExitTracking()
        model.presenter.pointerEntered(false)
    }

    private func trackMouse(at point: NSPoint) {
        guard !model.pointerInteractionActive else { return }
        guard model.notchSurfaceOnScreen || model.lockScreen.isSessionLocked else {
            clearPointerOwnership()
            return
        }
        if model.lockScreen.isSessionLocked {
            clearPointerOwnership()
            return
        }
        for record in panels {
            let inside = containsMouse(record, point: point)
            record.setIgnoresMouseEvents(!inside)
            if inside {
                if record !== active { activate(record) }
                if !record.pointerInside {
                    record.pointerInside = true
                    if record === active { model.presenter.pointerEntered(true) }
                    scheduleHover(record)
                }
            } else if record.pointerInside {
                record.pointerInside = false
                cancelPendingHover(record)
                if record === active {
                    model.presenter.pointerEntered(false)
                    if model.expanded, model.settings.autoCollapse, !model.pinned {
                        model.presenter.collapse()
                        updateVisibility()
                    }
                }
            }
        }
        syncHoverExitTracking()
    }

    private func recoverClick(on record: DesktopSurface, at point: CGPoint) {
        guard !model.pointerInteractionActive, !model.lockScreen.isSessionLocked,
              model.notchSurfaceOnScreen, model.presentation.phase == .collapsed,
              panels.contains(where: { $0 === record }), containsMouse(record, point: point) else { return }
        let host = record.host
        let scale = record === active ? model.hoverScale.width : 1
        let x = (point.x - record.panel.frame.midX) / scale + host.rootView.surfaceLayout.size.width / 2
        guard host.rootView.acceptsExpansionTap(x: x) else { return }
        trackMouse(at: point)
        guard record === active, record.pointerInside else { return }
        expand()
    }

    private func scheduleHover(_ record: DesktopSurface) {
        cancelPendingHover(record)
        guard model.settings.hoverEnabled else { return }
        // Keep the generation counter and increment on every scheduled hover;
        // pending work is invalidated by cancelPendingHover above.
        record.hoverGeneration += 1
        let work = DispatchWorkItem { [weak self, weak record] in
            MainActor.assumeIsolated {
                guard let self, let record, record === self.active,
                      record.pointerInside, self.model.settings.hoverEnabled,
                      !self.model.expanded, !self.model.pointerInteractionActive,
                      !self.model.lockScreen.isSessionLocked else { return }
                record.pendingHover = nil
                self.model.presenter.expandOnHover()
                self.updateVisibility()
            }
        }
        record.pendingHover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, model.settings.hoverDelay), execute: work)
    }

    private func cancelPendingHover(_ record: DesktopSurface) {
        record.pendingHover?.cancel()
        record.pendingHover = nil
    }

    func cancelPendingHover() {
        panels.forEach { cancelPendingHover($0) }
    }

    /// Test/verification entry for the active interaction screen.
    func pointerChanged(_ inside: Bool) {
        guard let active, !model.lockScreen.isSessionLocked else { return }
        if inside == active.pointerInside { return }
        active.pointerInside = inside
        active.setIgnoresMouseEvents(!inside)
        if inside {
            model.presenter.pointerEntered(true)
            scheduleHover(active)
        } else {
            cancelPendingHover(active)
            model.presenter.pointerEntered(false)
            if model.expanded, model.settings.autoCollapse, !model.pinned {
                model.presenter.collapse()
                updateVisibility()
            }
        }
        syncHoverExitTracking()
    }

    var verificationSecondaryPanels: [(view: NSView?, frame: NSRect, visible: Bool, identifier: String)] {
        panels.filter { $0 !== active }.map { ($0.panel.contentView, $0.panel.frame, $0.panel.isVisible, $0.id) }
    }

    #if VALORA_DEVELOPMENT
    var hasPendingHoverExpansion: Bool { panels.contains { $0.pendingHover != nil } }
    #endif
    var verificationPanelCount: Int { panels.count }
    var verificationActiveScreenID: String? { active?.id }
    var currentNotchDisplayFrame: CGRect? { active?.display.frame }
    private func lockTargetDisplay() -> DisplayDescriptor? {
        LockDisplayPolicy.select(from: displayProvider(), preference: model.settings.lockPreferences.display)
    }
    /// Never mount a music panel from an unrelated screen as lock fallback.
    var lockFallbackPanel: NotchPanel? {
        guard let target = lockTargetDisplay() else { return nil }
        return panels.first(where: { $0.id == target.id })?.panel
    }
    var verificationScreenIDs: [String] { panels.map(\.id) }
    func verificationActivateScreen(_ id: String) {
        guard let record = panels.first(where: { $0.id == id }) else { return }
        activate(record)
    }
    func verificationSetPointer(screenID: String, inside: Bool) {
        guard let record = panels.first(where: { $0.id == screenID }) else { return }
        if inside, record !== active { activate(record) }
        record.pointerInside = inside
        if record === active {
            model.presenter.pointerEntered(inside)
            if inside { scheduleHover(record) } else {
                cancelPendingHover(record)
                if model.expanded, model.settings.autoCollapse, !model.pinned {
                    model.presenter.collapse()
                    updateVisibility()
                }
            }
        }
        syncHoverExitTracking()
    }
    func verificationTrackChanged(identity: String?) { handleTrackChanged(identity) }
    func verificationTrackMouse(at point: CGPoint) { trackMouse(at: point) }
    func verificationUpdateVisibility() { updateVisibility() }
    var verificationHoverExitTrackingActive: Bool { hoverExitTimer?.isValid == true }
    func verificationFireHoverExitCheck() { hoverExitTimer?.fire() }
    /// Real window property reads/writes for the mouse-receive-state dedup:
    /// the setter here bypasses the idempotent helper to mimic another path.
    func verificationIgnoresMouseEvents(screenID: String) -> Bool? {
        guard let record = panels.first(where: { $0.id == screenID }) else { return nil }
        return record.panel.ignoresMouseEvents
    }
    func verificationSetIgnoresMouseEvents(screenID: String, _ value: Bool) {
        guard let record = panels.first(where: { $0.id == screenID }) else { return }
        record.panel.ignoresMouseEvents = value
        record.markIgnoresMouseEventsDirty()
    }
    func verificationPanelIsActive(_ id: String) -> Bool { active?.id == id }
    func verificationContains(screenID: String, point: CGPoint) -> Bool {
        guard let record = panels.first(where: { $0.id == screenID }) else { return false }
        return containsMouse(record, point: point)
    }

    func expand() {
        cancelPendingHover()
        model.presenter.expand()
        updateVisibility()
    }
    func collapse() {
        cancelPendingHover()
        model.presenter.collapse()
        updateVisibility()
    }

    // MARK: - Track-change target

    func handleTrackChanged(_ identity: String?) {
        guard !panels.isEmpty else { return }
        if model.expanded || model.presentation.phase != .collapsed {
            model.presenter.trackChanged(identity: identity)
            return
        }
        let target = peekTarget()
        if target !== active { activate(target) }
        model.presenter.trackChanged(identity: identity)
    }

    private func peekTarget() -> DesktopSurface {
        if let active, model.pointerInteractionActive || active.pointerInside { return active }
        if let inside = panels.first(where: { $0.pointerInside }) { return inside }
        let point = NSEvent.mouseLocation
        if let display = displayProvider().first(where: { $0.frame.contains(point) }),
           let record = panels.first(where: { $0.display.id == display.id }) {
            return record
        }
        return active ?? panels[0]
    }

    isolated deinit {
        hoverExitTimer?.invalidate()
        // The model holds its current receiver weakly. Teardown must neither
        // touch the unowned model nor detach a newer coordinator.
        for record in panels { record.close() }
        if let applicationObserver { NSWorkspace.shared.notificationCenter.removeObserver(applicationObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenStateMonitor?.stop()
    }
}

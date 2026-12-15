import AppKit
import ReferenceCore
import SwiftUI

/// A single enabled lock session owns either the dedicated top surface or a
/// membership for the desktop notch. It never drives lock phases, card state,
/// timing of the badge, or keyboard focus.
@MainActor
final class LockNotchSurface {
    private unowned let model: AppModel
    private let overlayWindowFactory: any LockPresentationWindowFactory
    private let notchWindowProvider: @MainActor () -> (any LockNotchWindow)?
    private let displayFrame: @MainActor () -> CGRect?
    private let scheduler: any LockScheduling
    private let lockSpace: (any LockPresentationSpace)?
    private let usePresentationSpace: Bool
    private let isComposited: @MainActor (Int) -> Bool?

    private var overlayWindow: (any LockPresentationWindow)?
    private var mountedNotchNumber: Int?
    private var failedOverlayFrame: CGRect?
    private var overlayCheckTask: (any LockScheduledTask)?
    private var notchCheckTask: (any LockScheduledTask)?
    private var mountGeneration: UInt64 = 0
    private var retired = false

    init(model: AppModel, overlayWindowFactory: any LockPresentationWindowFactory,
         notchWindowProvider: @escaping @MainActor () -> (any LockNotchWindow)?,
         displayFrame: @escaping @MainActor () -> CGRect?,
         scheduler: any LockScheduling, lockSpace: (any LockPresentationSpace)?,
         usePresentationSpace: Bool,
         isComposited: @escaping @MainActor (Int) -> Bool? = { NotchWindowDiagnostic.isWindowComposited($0) }) {
        self.model = model
        self.overlayWindowFactory = overlayWindowFactory
        self.notchWindowProvider = notchWindowProvider
        self.displayFrame = displayFrame
        self.scheduler = scheduler
        self.lockSpace = lockSpace
        self.usePresentationSpace = usePresentationSpace
        self.isComposited = isComposited
    }

    /// A failed migration stays suppressed for this frame until a new lock,
    /// wake or screen notification. Regular playback updates cannot retry it.
    func allowOverlayRetry() { failedOverlayFrame = nil }

    /// Stop scheduled checks before tearing down the cards. An escaped
    /// callback may outlive cancellation and window numbers can be recycled.
    func retireChecks() {
        retired = true
        overlayCheckTask?.cancel(); overlayCheckTask = nil
        cancelMountCheck()
    }

    private func cancelMountCheck() {
        // The same desktop panel can leave and re-enter the lock Space.
        // Its window number and object identity both survive that handoff.
        guard let check = notchCheckTask else { return }
        mountGeneration &+= 1
        notchCheckTask = nil
        check.cancel()
    }

    func unmount() {
        releaseOverlay()
        detachNotchIfNeeded()
    }

    isolated deinit {
        // The owner can disappear without a stop. No shared model reads or
        // publications are safe here, including those used by diagnostics.
        retireChecks()
        if let overlayWindow {
            overlayWindow.orderOut()
            lockSpace?.detachWindowNumber(overlayWindow.windowNumber)
            overlayWindow.clearRootView()
            overlayWindow.close()
        }
        if let mountedNotchNumber { lockSpace?.detachWindowNumber(mountedNotchNumber) }
    }

    func sync() {
        guard !retired else { return }
        // The phase is owned by receiveLocked/receiveSleep/receiveWake. The
        // real lock gets a dedicated top overlay; the ordinary desktop panel is
        // only a fallback when that overlay cannot be prepared.
        if model.lockScreen.overlayReady {
            if model.lockScreen.indicator.phase == .hidden && !model.lockScreen.isSessionLocked {
                releaseOverlay()
            } else {
                // The overlay owns the top surface. Never attach the ordinary
                // primary to the lock Space in parallel. Active-screen changes
                // arrive through notchWindowUpdates and only reposition the
                // already-prepared overlay; no timers or duplicate windows.
                repositionOverlay()
                recordOverlayState(reason: "phase:\(model.lockScreen.indicator.phase)")
                detachNotchIfNeeded()
                return
            }
        }
        // Keep the ordinary primary visible during the bounded `.locking`
        // collapse; create the isolated overlay only once the compact/music
        // surface has reached the neutral/locked presentation boundary.
        if model.lockScreen.isSessionLocked, model.lockScreen.indicator.phase != .hidden,
           model.lockScreen.indicator.phase != .locking,
           ensureOverlay() {
            return
        }
        if !model.lockScreen.isSessionLocked || model.lockScreen.indicator.phase == .hidden {
            releaseOverlay()
        }
        updateNotchMount(wanted: model.lockScreen.indicator.phase != .hidden)
    }

    /// Dedicated fixed-top lock overlay. It is created only for a real lock and
    /// is only allowed to become the owner after the owned window is migrated to
    /// exactly the target Space and verified. Failure keeps the known primary
    /// fallback visible.
    private func ensureOverlay() -> Bool {
        guard model.lockScreen.isSessionLocked else { return false }
        if model.lockScreen.overlayReady, overlayWindow != nil { return true }
        guard let lockSpace, let screenFrame = displayFrame(),
              screenFrame != failedOverlayFrame else { return false }
        let (window, migration) = overlayWindowFactory.prepareLockOverlay(frame: screenFrame, contents: AnyView(
            NotchView(model: model, settings: model.settings, compactOnly: false, allowsDynamic: false, lockSurface: true)),
            space: lockSpace)
        let verified = (migration["ok"] as? Bool) == true
        guard verified else {
            let reason = migration["reason"] as? String ?? "unknown"
            failedOverlayFrame = screenFrame
            NotchWindowDiagnostic.shared.recordOverlay(
                reason: "failure:\(reason)",
                phase: String(describing: model.lockScreen.indicator.phase),
                frame: window.frame, hostFrame: window.diagnosticHostFrame,
                visible: window.isVisible, sessionLocked: model.lockScreen.isSessionLocked,
                windowNumber: window.windowNumber,
                space: migration)
            window.orderOut()
            window.clearRootView()
            window.close()
            model.lockScreen.overlayReady = false
            return false
        }
        window.setAlphaValue(1)
        overlayWindow = window
        failedOverlayFrame = nil
        model.lockScreen.overlayReady = true
        window.orderFrontRegardless()
        detachNotchIfNeeded()
        scheduleOverlayCompositingCheck(window)
        NotchWindowDiagnostic.shared.recordOverlay(
            reason: "ready", phase: String(describing: model.lockScreen.indicator.phase),
            frame: window.frame, hostFrame: window.diagnosticHostFrame,
            visible: window.isVisible, sessionLocked: model.lockScreen.isSessionLocked,
            windowNumber: window.windowNumber, space: diagnosticSpaceSnapshot(windowNumber: window.windowNumber))
        return true
    }

    private func repositionOverlay() {
        guard let overlayWindow, let frame = displayFrame() else { return }
        let origin = NotchDisplayLayout.canvas(on: frame).origin
        if overlayWindow.frame.origin != origin { overlayWindow.setFrameOrigin(origin) }
        recordOverlayState(reason: "reposition")
    }

    /// The owned Space only helps if the surface is really composited. Check once
    /// per attempt and fall back to the known-visible user-session surface when
    /// the window is definitely not on screen; no timer, no retry loop.
    private func scheduleOverlayCompositingCheck(_ window: any LockPresentationWindow) {
        let windowNumber = window.windowNumber
        overlayCheckTask?.cancel()
        overlayCheckTask = nil
        guard windowNumber > 0 else { return }
        overlayCheckTask = scheduler.schedule(after: 0.25) { [weak self, weak window] in
            guard let self, !self.retired, let window, self.overlayWindow === window,
                  self.model.lockScreen.overlayReady, window.windowNumber == windowNumber else { return }
            guard self.isComposited(windowNumber) == false else { return }
            self.releaseOverlay()
            self.updateNotchMount(wanted: self.model.lockScreen.indicator.phase != .hidden)
        }
    }

    private func recordOverlayState(reason: String) {
        guard NotchWindowDiagnostic.shared.isEnabled, let overlayWindow else { return }
        NotchWindowDiagnostic.shared.recordOverlay(
            reason: reason, phase: String(describing: model.lockScreen.indicator.phase),
            frame: overlayWindow.frame, hostFrame: overlayWindow.diagnosticHostFrame,
            visible: overlayWindow.isVisible, sessionLocked: model.lockScreen.isSessionLocked,
            windowNumber: overlayWindow.windowNumber,
            space: diagnosticSpaceSnapshot(windowNumber: overlayWindow.windowNumber))
    }

    func releaseOverlay() {
        guard let overlayWindow else {
            if model.lockScreen.overlayReady { model.lockScreen.overlayReady = false }
            return
        }
        lockSpace?.detachWindowNumber(overlayWindow.windowNumber)
        NotchWindowDiagnostic.shared.recordOverlay(
            reason: "release", phase: String(describing: model.lockScreen.indicator.phase),
            frame: overlayWindow.frame, hostFrame: overlayWindow.diagnosticHostFrame,
            visible: overlayWindow.isVisible, sessionLocked: model.lockScreen.isSessionLocked,
            windowNumber: overlayWindow.windowNumber, space: diagnosticSpaceSnapshot(windowNumber: overlayWindow.windowNumber))
        overlayWindow.orderOut()
        overlayWindow.clearRootView()
        overlayWindow.close()
        self.overlayWindow = nil
        model.lockScreen.overlayReady = false
    }

    private func updateNotchMount(wanted: Bool) {
        let number = notchWindowProvider()?.windowNumber
        let current = (number ?? 0) > 0 ? number : nil
        let before = diagnosticSpaceSnapshot(windowNumber: mountedNotchNumber ?? current)
        if let mounted = mountedNotchNumber, mounted != current || !wanted {
            cancelMountCheck()
            lockSpace?.detachWindowNumber(mounted)
            mountedNotchNumber = nil
        }
        if wanted, let current, mountedNotchNumber != current {
            // Prefer the owned-Space-only mount so the panel keeps its physical
            // top edge through the lock/unlock zoom. The known-visible add-only
            // membership stays as the fallback when that is refused.
            let exclusive = usePresentationSpace
                && lockSpace?.migrateWindowNumberExclusively(current)["ok"] as? Bool == true
            if !usePresentationSpace || exclusive || lockSpace?.attachWindowNumber(current) == true {
                mountedNotchNumber = current
                model.lockScreen.notchMounted = true
                if exclusive { scheduleNotchCompositingCheck(windowNumber: current) }
            } else {
                model.lockScreen.notchMounted = false
            }
        } else {
            let mounted = wanted && mountedNotchNumber != nil
            if model.lockScreen.notchMounted != mounted { model.lockScreen.notchMounted = mounted }
        }
        recordDiagnosticSpace(reason: "notch-mount", before: before,
                              windowNumber: current ?? mountedNotchNumber ?? 0)
    }

    private func detachNotchIfNeeded() {
        cancelMountCheck()
        let mountedBefore = mountedNotchNumber
        let before = diagnosticSpaceSnapshot(windowNumber: mountedBefore)
        if let mounted = mountedNotchNumber { lockSpace?.detachWindowNumber(mounted) }
        mountedNotchNumber = nil
        if model.lockScreen.notchMounted { model.lockScreen.notchMounted = false }
        recordDiagnosticSpace(reason: "notch-detach", before: before,
                              windowNumber: mountedBefore ?? 0)
    }

    /// Same one-shot guard as the overlay: an owned-Space-only notch must prove
    /// it is composited, otherwise the add-only membership is restored so the
    /// lock never loses its top surface.
    private func scheduleNotchCompositingCheck(windowNumber: Int) {
        cancelMountCheck()
        guard windowNumber > 0 else { return }
        let generation = mountGeneration
        notchCheckTask = scheduler.schedule(after: 0.25) { [weak self] in
            guard let self, !self.retired, self.mountGeneration == generation,
                  self.mountedNotchNumber == windowNumber else { return }
            guard self.isComposited(windowNumber) == false else { return }
            self.lockSpace?.detachWindowNumber(windowNumber)
            self.mountedNotchNumber = nil
            _ = self.lockSpace?.attachWindowNumber(windowNumber)
            self.mountedNotchNumber = windowNumber
            self.model.lockScreen.notchMounted = true
            self.recordDiagnosticSpace(reason: "notch-fallback",
                                       before: ["reason": "not-composited"],
                                       windowNumber: windowNumber)
        }
    }

    private func diagnosticSpaceSnapshot(windowNumber: Int?) -> [String: Any] {
        guard NotchWindowDiagnostic.shared.isEnabled else { return [:] }
        guard let values = lockSpace?.diagnostic() else {
            return ["created": false, "windowSpaces": "unknown"]
        }
        var result: [String: Any] = ["query": "ok"]
        for (key, value) in values { result[String(describing: key)] = value }
        if let windowNumber, windowNumber > 0 {
            if let spaces = lockSpace?.windowSpaceIDs(windowNumber) {
                result["windowSpaces"] = spaces
            } else {
                result["windowSpaces"] = "unknown"
            }
        } else {
            result["windowSpaces"] = "unknown"
        }
        return result
    }

    private func recordDiagnosticSpace(reason: String, before: [String: Any], windowNumber: Int) {
        guard NotchWindowDiagnostic.shared.isEnabled else { return }
        let after = diagnosticSpaceSnapshot(windowNumber: windowNumber > 0 ? windowNumber : nil)
        guard String(describing: before) != String(describing: after) else { return }
        NotchWindowDiagnostic.shared.recordSpace(
            reason: reason,
            phase: String(describing: model.lockScreen.indicator.phase),
            sessionLocked: model.lockScreen.isSessionLocked,
            windowNumber: windowNumber,
            before: before,
            after: after)
    }
}

extension LockPresentationWindowFactory {
    func prepareLockOverlay(frame screenFrame: CGRect, contents: AnyView, space: any LockPresentationSpace)
        -> (any LockPresentationWindow, [String: Any]) {
        let canvas = NotchDisplayLayout.canvas(on: screenFrame)
        let window = makeWindow(
            size: canvas.size,
            level: NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1),
            ignoresMouseEvents: true)
        window.setRootView(contents)
        window.setFrameOrigin(canvas.origin)
        // A not-yet-ordered NSWindow has no Space membership for the conservative
        // migration precheck. Order it transparently so it joins the normal
        // desktop Space, migrate it, then reveal only after verification. It is
        // never visible alongside primary before `lockOverlayReady`.
        window.setAlphaValue(0)
        window.orderFrontRegardless()
        let number = window.windowNumber
        // A freshly ordered window has no Space membership yet, which is a legal
        // starting point rather than a failure. The exclusive migration adds the
        // owned Space and drops any user-session membership so the surface does
        // not ride the lock/unlock zoom of the ordinary desktop.
        let migration: [String: Any] = number > 0
            ? space.migrateWindowNumberExclusively(number)
            : ["ok": false, "reason": "no-window-number"]
        return (window, migration)
    }
}

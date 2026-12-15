import AppKit
import SwiftUI
import ReferenceCore

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The notch is an edge-anchored, programmatically positioned panel. AppKit
    /// may otherwise constrain a window to the visible frame/menu-bar area
    /// during screen/Space transitions, producing a short down-shifted notch.
    /// This does not add an offset; it preserves the caller's full-screen top
    /// coordinate. Normal user-driven window movement never applies here.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
final class EdgeHostingView: NSHostingView<NotchView> {
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }
    var trackingSize: CGSize = .zero
    var onPointerBoundary: (() -> Void)?
    private var pointerTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingSize.width > 0, trackingSize.height > 0 else {
            if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
            pointerTrackingArea = nil
            return
        }
        let rect = CGRect(x: (bounds.width - trackingSize.width) / 2, y: 0,
                          width: trackingSize.width, height: trackingSize.height)
        // Keep the live area when its geometry is unchanged. Check membership
        // as well: AppKit/remounting may have removed a previously stored area.
        if let pointerTrackingArea, pointerTrackingArea.rect == rect,
           trackingAreas.contains(where: { $0 === pointerTrackingArea }) { return }
        if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
        let area = NSTrackingArea(rect: rect,
                                  options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onPointerBoundary?()
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        onPointerBoundary?()
        super.mouseExited(with: event)
    }
}

final class NotchHoverSensorView: NSView, NSGestureRecognizerDelegate {
    // A stationary pointer can miss entry when the visible notch grows under it.
    // Only recognize a click actually delivered to this small child window.
    var onClick: ((CGPoint) -> Void)?

    func installClickRecovery() {
        let click = NSClickGestureRecognizer(target: self, action: #selector(recoverClick(_:)))
        click.delegate = self
        addGestureRecognizer(click)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        event.type == .leftMouseDown && !event.modifierFlags.contains(.control)
    }

    @objc private func recoverClick(_ click: NSClickGestureRecognizer) {
        guard click.state == .ended, let window, window.isVisible else { return }
        let point = click.location(in: self)
        guard bounds.contains(point) else { return }
        onClick?(window.convertPoint(toScreen: convert(point, to: nil)))
    }

    var onPointerEvent: (() -> Void)?
    private var pointerTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onPointerEvent?() }
    override func mouseExited(with event: NSEvent) { onPointerEvent?() }
}

#if VALORA_DEVELOPMENT
/// Debug observability: counts real `ignoresMouseEvents` window assignments at
/// the dedup helper site. `assignments` can only increase when the NSWindow
/// setter was actually invoked; `skippedUnchanged` counts events whose target
/// already matched the window's live property.
@MainActor
enum PointerStateDiagnostics {
    private(set) static var assignments = 0
    private(set) static var skippedUnchanged = 0
    static func reset() {
        assignments = 0
        skippedUnchanged = 0
    }
    static func recordAssignment() { assignments += 1 }
    static func recordSkipped() { skippedUnchanged += 1 }
}
#endif

/// Owns the AppKit objects and the input state of one display. Window
/// replacement and coordinator shutdown use exactly the same teardown.
@MainActor
final class DesktopSurface {
    private(set) var layout: NotchDisplayLayout
    var id: String { layout.display.id }
    var display: DisplayDescriptor { layout.display }
    var geometry: NotchGeometry { layout.geometry }
    let panel: NotchPanel
    let host: EdgeHostingView
    private var showsFullCanvas = false
    var pointerInside = false
    var pendingHover: DispatchWorkItem?
    var hoverGeneration = 0
    private var moveObserver: NSObjectProtocol?
    private var hoverSensor: NSPanel?
    private var hitRegion = DesktopHitRegion()

    // Keep pointer events independent of AppKit frame and visibility reads.
    private var surfaceFrame: CGRect
    private var surfaceVisible = false
    private var lastIgnoresMouseEvents: Bool
    private var ignoresMouseEventsDirty = false

    init(layout: NotchDisplayLayout, model: AppModel,
         trackingSize: (DesktopSurface) -> CGSize,
         onBoundary: @escaping () -> Void,
         onClick: @escaping @MainActor (DesktopSurface, CGPoint) -> Void,
         onMove: @escaping @MainActor (NotchPanel) -> Void) {
        let window = NotchPanel(contentRect:layout.compactWindowFrame, styleMask:[.borderless,.nonactivatingPanel], backing:.buffered, defer:false)
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false; window.isMovable = false
        window.isReleasedWhenClosed = false; window.hidesOnDeactivate = false; window.canBecomeVisibleWithoutLogin = true
        window.collectionBehavior = [.canJoinAllSpaces,.stationary,.ignoresCycle,.fullScreenAuxiliary]
        window.level = NSWindow.Level(rawValue:Int(CGShieldingWindowLevel())+1)
        window.ignoresMouseEvents = true; window.acceptsMouseMovedEvents = true; window.animationBehavior = .none
        window.sharingType = model.settings.hideFromScreenCapture ? .none : .readOnly
        window.identifier = NSUserInterfaceItemIdentifier(layout.display.id)
        let host = EdgeHostingView(rootView: NotchView(model:model, settings:model.settings,
                                                       compactOnly:true, geometryOverride:layout.geometry,
                                                       allowsDynamic:false))
        host.sizingOptions = []
        host.onPointerBoundary = onBoundary

        // A stable 624 × 320 host stays at the same screen coordinates through
        // the entire transition. Only its outer viewport changes. Resizing the
        // hosting view itself changes the layout and interrupts the spring.
        let viewport = NSView(frame: NSRect(origin: .zero, size: layout.compactWindowFrame.size))
        host.frame.size = layout.canvasFrame.size
        host.translatesAutoresizingMaskIntoConstraints = false
        viewport.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: viewport.topAnchor),
            host.centerXAnchor.constraint(equalTo: viewport.centerXAnchor),
            host.widthAnchor.constraint(equalToConstant: layout.canvasFrame.width),
            host.heightAnchor.constraint(equalToConstant: layout.canvasFrame.height)
        ])
        window.contentView = viewport
        self.host = host
        self.layout = layout
        self.panel = window
        self.lastIgnoresMouseEvents = window.ignoresMouseEvents
        self.surfaceFrame = window.frame

        let frame = layout.sensorFrame(size: trackingSize(self))
        let sensor = NSPanel(contentRect: frame,
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        sensor.isOpaque = false
        sensor.backgroundColor = .clear
        sensor.hasShadow = false
        sensor.isMovable = false
        sensor.isReleasedWhenClosed = false
        sensor.hidesOnDeactivate = false
        sensor.canBecomeVisibleWithoutLogin = true
        sensor.ignoresMouseEvents = false
        sensor.animationBehavior = .none
        sensor.level = panel.level
        sensor.collectionBehavior = panel.collectionBehavior
        let view = NotchHoverSensorView(frame: NSRect(origin: .zero, size: frame.size))
        view.onPointerEvent = onBoundary
        view.onClick = { [weak self] point in
            if let self { onClick(self, point) }
        }
        view.installClickRecovery()
        sensor.contentView = view
        hoverSensor = sensor
        panel.addChildWindow(sensor, ordered: .below)
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak panel] _ in
            MainActor.assumeIsolated {
                if let panel { onMove(panel) }
            }
        }
    }

    private func updateTrackingGeometry(size: CGSize) {
        host.trackingSize = size
        host.updateTrackingAreas()
        let frame = layout.sensorFrame(size: size)
        if let hoverSensor, hoverSensor.frame != frame {
            hoverSensor.setFrame(frame, display: false)
        }
    }

    func reposition(_ layout: NotchDisplayLayout, trackingSize: () -> CGSize) {
        self.layout = layout
        panel.identifier = NSUserInterfaceItemIdentifier(layout.display.id)
        anchor()
        updateTrackingGeometry(size: trackingSize())
    }

    func anchor() {
        let target = showsFullCanvas ? layout.canvasFrame : layout.compactWindowFrame
        if panel.frame != target { panel.setFrame(target, display: false) }
        surfaceFrame = panel.frame
    }

    func orderFront(fullCanvas: Bool, trackingSize: () -> CGSize) {
        showsFullCanvas = fullCanvas
        // Keep the exact-notch sensor below the animation canvas.
        resetMouseEvents(ignoring: !pointerInside)
        anchor()
        updateTrackingGeometry(size: trackingSize())
        hoverSensor?.orderFrontRegardless()
        panel.orderFrontRegardless()
        surfaceVisible = true
    }

    func orderOut(clearPointer: Bool) {
        if clearPointer {
            pendingHover?.cancel()
            pendingHover = nil
            pointerInside = false
        }
        panel.orderOut(nil)
        resetMouseEvents(ignoring: true)
        surfaceVisible = false
    }

    func close() {
        pendingHover?.cancel()
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
            self.moveObserver = nil
        }
        panel.orderOut(nil)
        hoverSensor?.orderOut(nil)
        hoverSensor?.contentView = nil
        hoverSensor?.close()
        hoverSensor = nil
        panel.contentView = nil
        panel.close()
    }

    func contains(_ point: CGPoint, resolve: () -> (NotchSurfaceLayout, CGSize)) -> Bool {
        hitRegion.contains(point, in: surfaceFrame, visible: surfaceVisible, resolve: resolve)
    }

    func resetMouseEvents(ignoring value: Bool) {
        if panel.ignoresMouseEvents != value { panel.ignoresMouseEvents = value }
        lastIgnoresMouseEvents = value
    }

    func markIgnoresMouseEventsDirty() {
        ignoresMouseEventsDirty = true
    }

    func setIgnoresMouseEvents(_ value: Bool) {
        if ignoresMouseEventsDirty {
            lastIgnoresMouseEvents = panel.ignoresMouseEvents
            ignoresMouseEventsDirty = false
        }
        guard lastIgnoresMouseEvents != value else {
            #if VALORA_DEVELOPMENT
            PointerStateDiagnostics.recordSkipped()
            #endif
            return
        }
        lastIgnoresMouseEvents = value
        panel.ignoresMouseEvents = value
        #if VALORA_DEVELOPMENT
        PointerStateDiagnostics.recordAssignment()
        #endif
    }
}

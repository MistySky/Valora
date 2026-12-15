import Foundation
import ReferenceCore

extension DisplayDescriptor {
    func notchGeometry(simulated: Bool) -> NotchGeometry {
        .calculate(screenWidth: frame.width, safeAreaTop: safeAreaTop,
                   auxiliaryLeftWidth: auxiliaryLeftWidth, auxiliaryRightWidth: auxiliaryRightWidth,
                   menuBarHeight: menuBarHeight, simulated: simulated)
    }
}

/// One desktop placement replaces all three values together, even when
/// a screen keeps its ID across a change in resolution or arrangement.
struct NotchDisplayLayout: Equatable, Sendable {
    let display: DisplayDescriptor
    let geometry: NotchGeometry
    let canvasFrame: CGRect
    let compactWindowFrame: CGRect

    init(display: DisplayDescriptor, simulated: Bool) {
        self.display = display
        geometry = display.notchGeometry(simulated: simulated)
        canvasFrame = Self.canvas(on: display.frame)

        // AppKit requests background movement throughout a window, even when
        // it is transparent, ignores clicks and has no tracking areas. Trim
        // only unused pixels. Never propose the window size to SwiftUI.
        let peek = PresentationMetrics.stationarySize(geometry: geometry, simulated: simulated,
            liveActivity: .playing, quickPeek: .playing)
        let inset = NotchContour.stationary(geometry: geometry, simulated: simulated, expanded: false,
            expandedCorners: false, active: true, visibleHeight: peek.height).topInset
        let hover = NotchHoverMetrics.scale(inside: true, expanded: false)
        // Leave a second hover excursion for the spring. The whole player
        // width covers both wings, the inline lyric slot and the shoulders.
        let height = ceil(inset + peek.height * (1 + 2 * (hover.height - 1)))
        let side = max(0, floor((canvasFrame.width - geometry.expanded.width) / 2))
        let size = CGSize(width: canvasFrame.width - 2 * side, height: min(canvasFrame.height, height))
        compactWindowFrame = CGRect(origin: Self.origin(on: display.frame, for: size), size: size)
    }

    /// Desktop and lock overlays use identical top-centred rendering bounds.
    /// The lock coordinator can supply a frame independently of its descriptor.
    static func canvas(on screen: CGRect) -> CGRect {
        let size = CGSize(width: 624, height: 320)
        return CGRect(origin: origin(on: screen, for: size), size: size)
    }

    func sensorFrame(size: CGSize) -> CGRect {
        // Only the backing window has a one-point minimum. Its anchor uses
        // the original tracking size, including zero during a transition.
        CGRect(origin: Self.origin(on: display.frame, for: size),
               size: CGSize(width: max(1, size.width), height: max(1, size.height)))
    }

    private static func origin(on screen: CGRect, for size: CGSize) -> CGPoint {
        CGPoint(x: screen.midX - size.width / 2, y: screen.maxY - size.height)
    }
}

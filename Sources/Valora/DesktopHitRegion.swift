import SwiftUI
import ReferenceCore

#if VALORA_DEVELOPMENT
/// Debug seam: proves the conservative prefilter actually skipped the expensive
/// `NotchShape.path(in:)` construction, and that near points still use it.
@MainActor
enum NotchHitTestDiagnostics {
    private(set) static var pathConstructions = 0
    private(set) static var prefilterExclusions = 0
    private(set) static var coarseExclusions = 0
    static func reset() {
        pathConstructions = 0
        prefilterExclusions = 0
        coarseExclusions = 0
    }
    static func recordPathConstruction() { pathConstructions += 1 }
    static func recordPrefilterExclusion() { prefilterExclusions += 1 }
    static func recordCoarseExclusion() { coarseExclusions += 1 }
}
#endif

/// One cached local-space path per panel. A moved panel or a change of hover
/// scale only changes the conversion of screen points, never the path itself.
@MainActor
struct DesktopHitRegion {
    private struct Key: Equatable {
        let size: CGSize
        let topRadius: CGFloat
        let bottomRadius: CGFloat
        let style: NotchContourStyle
    }

    private var cached: (key: Key, path: CGPath)?

    /// Resolve the current layout only when the pointer is near a visible
    /// panel. The layout and hover scale must come from this event.
    mutating func contains(_ point: CGPoint, in frame: CGRect, visible: Bool,
                           resolve: () -> (NotchSurfaceLayout, CGSize)) -> Bool {
        guard visible else { return false }
        if let bounds = Self.coarseHoverBounds(for: frame), !bounds.contains(point) {
            #if VALORA_DEVELOPMENT
            NotchHitTestDiagnostics.recordCoarseExclusion()
            #endif
            return false
        }
        let (layout, scale) = resolve()
        let size = layout.size
        let contour = layout.contour
        let local = Self.localPoint(point, in: frame, size: size, contour: contour, scale: scale)
        guard Self.requiresPath(local, size: size, contour: contour, scale: scale) else { return false }

        let key = Key(size: size, topRadius: contour.topRadius,
                      bottomRadius: contour.bottomRadius, style: contour.style)
        let path: CGPath
        if let cached, cached.key == key {
            path = cached.path
        } else {
            path = Self.makePath(size: size, contour: contour).cgPath
            cached = (key, path)
        }
        return path.contains(local, using: .winding)
    }

    private static func localPoint(_ point: CGPoint, in frame: CGRect, size: CGSize,
                                   contour: NotchContour, scale: CGSize) -> CGPoint {
        NotchHoverMetrics.localPoint(centeredX: point.x - frame.midX,
                                     topY: frame.maxY - point.y - contour.topInset,
                                     size: size, scale: scale)
    }

    private static func requiresPath(_ local: CGPoint, size: CGSize, contour: NotchContour,
                                     scale: CGSize) -> Bool {
        guard scale.width.isFinite, scale.height.isFinite,
              scale.width > 0, scale.height > 0 else { return true }
        if let bounds = conservativeHoverBounds(size: size, contour: contour),
           isStrictlyOutside(bounds, local) {
            #if VALORA_DEVELOPMENT
            NotchHitTestDiagnostics.recordPrefilterExclusion()
            #endif
            return false
        }
        return true
    }

    private static func makePath(size: CGSize, contour: NotchContour) -> Path {
        #if VALORA_DEVELOPMENT
        NotchHitTestDiagnostics.recordPathConstruction()
        #endif
        return NotchShape(topRadius: contour.topRadius, bottomRadius: contour.bottomRadius,
                          style: contour.style).path(in: CGRect(origin: .zero, size: size))
    }

    #if VALORA_DEVELOPMENT
    /// Keep the uncached SwiftUI path as a reference for the geometry tests.
    static func uncachedContains(_ point: CGPoint, in frame: CGRect, size: CGSize,
                                 contour: NotchContour, scale: CGSize) -> Bool {
        let local = localPoint(point, in: frame, size: size, contour: contour, scale: scale)
        return uncachedContains(local, size: size, contour: contour, scale: scale)
    }

    static func uncachedContains(_ local: CGPoint, size: CGSize, contour: NotchContour,
                                 scale: CGSize = CGSize(width: 1, height: 1)) -> Bool {
        if local.x.isFinite && local.y.isFinite,
           !requiresPath(local, size: size, contour: contour, scale: scale) { return false }
        return makePath(size: size, contour: contour).contains(local)
    }
    #endif

    /// Screen-space superset of the visible shape. Checking this before asking
    /// the model for its presentation size/contour keeps the common case (the
    /// pointer is anywhere else on the desktop) independent of SwiftUI geometry
    /// and path construction. The margin covers the notch shoulders/hover scale
    /// and only makes the prefilter more permissive.
    private static let coarseHoverMargin: CGFloat = 96

    private static func coarseHoverBounds(for panelFrame: CGRect) -> CGRect? {
        guard !panelFrame.isNull, !panelFrame.isEmpty,
              panelFrame.width.isFinite, panelFrame.height.isFinite else { return nil }
        return panelFrame.insetBy(dx: -coarseHoverMargin, dy: -coarseHoverMargin)
    }

    /// Conservative axis-aligned superset of `NotchShape.path(in:)` for the
    /// same rect. Returns nil for non-finite or implausible geometry so the
    /// caller always falls back to the exact path.
    private static func conservativeHoverBounds(size: CGSize, contour: NotchContour) -> CGRect? {
        let width = size.width, height = size.height
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width <= 1_000_000, height <= 1_000_000,
              contour.topRadius.isFinite, contour.bottomRadius.isFinite,
              contour.topRadius >= 0, contour.bottomRadius >= 0 else { return nil }
        switch contour.style {
        case .pill:
            // Continuous rounded rect: always inside its own rect.
            return CGRect(origin: .zero, size: size)
        case .notch:
            // Mirrors NotchShape's own clamping, without building the path.
            let b = max(0, min(contour.bottomRadius, min(width / 2, height)))
            let t = max(0, min(contour.topRadius, min(24, height - b)))
            guard b.isFinite, t.isFinite else { return nil }
            // Body [0,width]x[0,height] plus each top shoulder rect extending
            // 2*t sideways and 2*t down from the top edge.
            let extensionX = 2 * t
            return CGRect(x: -extensionX, y: 0,
                          width: width + 2 * extensionX,
                          height: max(height, extensionX))
        }
    }

    /// Strictly outside only: the shoulder/body boundary itself still goes
    /// through the original path check.
    private static func isStrictlyOutside(_ bounds: CGRect, _ point: CGPoint) -> Bool {
        point.x < bounds.minX || point.x > bounds.maxX
            || point.y < bounds.minY || point.y > bounds.maxY
    }
}

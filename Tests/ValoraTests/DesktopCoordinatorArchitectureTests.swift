import SwiftUI
import XCTest
import ReferenceCore
@testable import Valora

/// Exercises the same per-panel cache used for pointer events without
/// constructing NSWindows or sampling the user's pointer.
@MainActor
final class DesktopCoordinatorArchitectureTests: XCTestCase {
    private let frame = CGRect(x: -1920, y: -200, width: 624, height: 320)
    private let unit = CGSize(width: 1, height: 1)

    private func surface(width: CGFloat = 140, height: CGFloat = 32,
                         simulated: Bool = true, active: Bool = true) -> NotchSurfaceLayout {
        let geometry = NotchGeometry.calculate(screenWidth: 1512, safeAreaTop: 0,
            auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24, simulated: simulated)
        let contour = NotchContour.stationary(geometry: geometry, simulated: simulated,
            expanded: false, expandedCorners: false, active: active, visibleHeight: height)
        return NotchSurfaceLayout(size: CGSize(width: width, height: height), contour: contour)
    }

    func testHiddenAndDistantPointsNeverResolveThePresentation() {
        var region = DesktopHitRegion()
        let layout = surface()
        var reads = 0
        func resolve() -> (NotchSurfaceLayout, CGSize) {
            reads += 1
            return (layout, unit)
        }
        let near = CGPoint(x: frame.midX, y: frame.maxY - 10)
        let far = CGPoint(x: frame.maxX + 97, y: near.y)
        NotchHitTestDiagnostics.reset()
        XCTAssertFalse(region.contains(near, in: frame, visible: false, resolve: resolve))
        XCTAssertFalse(region.contains(far, in: frame, visible: true, resolve: resolve))
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(NotchHitTestDiagnostics.coarseExclusions, 1)
        let miss = CGPoint(x: frame.midX, y: frame.maxY - 48)
        XCTAssertFalse(region.contains(miss, in: frame, visible: true, resolve: resolve))
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(NotchHitTestDiagnostics.prefilterExclusions, 1)
        XCTAssertEqual(NotchHitTestDiagnostics.pathConstructions, 0)
    }

    func testPanelMovementAndHoverReuseThePathButRecomputeLocalCoordinates() {
        var region = DesktopHitRegion()
        let layout = surface()
        let hover = NotchHoverMetrics.scale(inside: true, expanded: false)
        let point = CGPoint(x: frame.midX + 72, y: frame.maxY - 19)
        let moved = frame.offsetBy(dx: 32.5, dy: 1.5)
        NotchHitTestDiagnostics.reset()
        XCTAssertFalse(region.contains(point, in: frame, visible: true) { (layout, unit) })
        XCTAssertTrue(region.contains(point, in: frame, visible: true) { (layout, hover) })
        XCTAssertTrue(region.contains(point, in: moved, visible: true) { (layout, unit) })
        XCTAssertEqual(NotchHitTestDiagnostics.pathConstructions, 1)
    }

    func testCacheIsLocalToOneScreenAndRebuildsForShapeChanges() {
        var first = DesktopHitRegion()
        var second = DesktopHitRegion()
        let point = CGPoint(x: frame.midX, y: frame.maxY - 10)
        let original = surface()
        NotchHitTestDiagnostics.reset()
        XCTAssertTrue(second.contains(point, in: frame, visible: true) { (original, unit) })
        let layouts = [original, surface(active: false), surface(width: 160, active: false),
                       surface(width: 160, height: 48, active: false),
                       surface(width: 160, height: 48, simulated: false, active: false)]
        for layout in layouts {
            XCTAssertTrue(first.contains(point, in: frame, visible: true) { (layout, unit) })
        }
        XCTAssertTrue(second.contains(point, in: frame, visible: true) { (original, unit) })
        XCTAssertEqual(NotchHitTestDiagnostics.pathConstructions, layouts.count + 1)
    }

    func testProductionHitRegionMatchesDirectPathAcrossShouldersInsetsAndScales() {
        var region = DesktopHitRegion()
        let hover = NotchHoverMetrics.scale(inside: true, expanded: false)
        let horizontal: [CGFloat] = [-95, -81, -69, -60, 0, 60, 69, 81, 95]
        let vertical: [CGFloat] = [-1, 1, 2.5, 6, 16, 31.5, 36, 58]
        for layout in [surface(), surface(simulated: false), surface(height: 48, active: false)] {
            let contour = layout.contour
            let path = NotchShape(topRadius: contour.topRadius, bottomRadius: contour.bottomRadius,
                                  style: contour.style).path(in: CGRect(origin: .zero, size: layout.size)).cgPath
            for scale in [unit, hover] {
                for dx in horizontal {
                    for dy in vertical {
                        let point = CGPoint(x: frame.midX + dx, y: frame.maxY - dy)
                        let local = CGPoint(x: dx / scale.width + layout.size.width / 2,
                                            y: (dy - contour.topInset) / scale.height)
                        let expected = path.contains(local, using: .winding)
                        XCTAssertEqual(region.contains(point, in: frame, visible: true) { (layout, scale) },
                                       expected, "point \(point) local \(local) scale \(scale)")
                    }
                }
            }
        }
    }

    func testInvalidScaleBypassesTheLocalPrefilter() {
        var region = DesktopHitRegion()
        let layout = surface()
        let point = CGPoint(x: frame.midX + 180, y: frame.maxY - 5)
        NotchHitTestDiagnostics.reset()
        XCTAssertFalse(region.contains(point, in: frame, visible: true) {
            (layout, CGSize(width: -1, height: 1))
        })
        XCTAssertEqual(NotchHitTestDiagnostics.pathConstructions, 1)
        XCTAssertEqual(NotchHitTestDiagnostics.prefilterExclusions, 0)
    }
}

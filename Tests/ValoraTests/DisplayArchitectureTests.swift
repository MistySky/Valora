import Foundation
import ReferenceCore
import XCTest
@testable import Valora

final class DisplayArchitectureTests: XCTestCase {
    private func screen(_ frame: CGRect, safeArea: CGFloat = 0, left: CGFloat? = nil,
                        right: CGFloat? = nil, menuBar: CGFloat = 25) -> DisplayDescriptor {
        DisplayDescriptor(id: "fixture", name: "Fixture", frame: frame, safeAreaTop: safeArea,
                          auxiliaryLeftWidth: left, auxiliaryRightWidth: right,
                          menuBarHeight: menuBar)
    }

    func testDesktopAndLockShareExactTopAnchorAcrossScreenArrangements() {
        for frame in [CGRect(x: 0, y: 0, width: 1728, height: 1117),
                      CGRect(x: -1920, y: -200, width: 1920, height: 1080),
                      CGRect(x: 1728, y: -1500, width: 1441, height: 900),
                      CGRect(x: -123.25, y: 30.5, width: 988.5, height: 720.25)] {
            let expected = CGRect(x: frame.midX - 312, y: frame.maxY - 320, width: 624, height: 320)
            XCTAssertEqual(NotchDisplayLayout.canvas(on: frame), expected)
            for simulated in [false, true] {
                let desktop = NotchDisplayLayout(display: screen(frame), simulated: simulated)
                XCTAssertEqual(desktop.canvasFrame, expected)
                XCTAssertEqual(desktop.geometry, LockDisplayPolicy.geometry(for: desktop.display,
                                                                           simulated: simulated))
            }
        }
    }

    func testSameIDReconfigurationReplacesGeometryAndCanvasTogether() {
        let original = screen(CGRect(x: -1920, y: -200, width: 1920, height: 1080))
        let replacement = screen(CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                 safeArea: 32, left: 771.5, right: 771.5, menuBar: 32)
        let first = NotchDisplayLayout(display: original, simulated: true)
        let second = NotchDisplayLayout(display: replacement, simulated: true)
        XCTAssertEqual(first.display.id, second.display.id)
        XCTAssertEqual(first.canvasFrame.origin, CGPoint(x: -1272, y: 560))
        XCTAssertEqual(first.geometry.compact, CGSize(width: 140, height: 24))
        XCTAssertFalse(first.geometry.hasPhysicalNotch)
        XCTAssertEqual(second.canvasFrame.origin, CGPoint(x: 552, y: 797))
        XCTAssertEqual(second.geometry.compact, CGSize(width: 185, height: 32))
        XCTAssertTrue(second.geometry.hasPhysicalNotch)
        XCTAssertEqual(second.geometry, LockDisplayPolicy.geometry(for: replacement))
        XCTAssertEqual(second.geometry, LockDisplayPolicy.geometry(for: replacement, simulated: true))
    }

    func testPartialSafeAreaRetainsDistinctDesktopAndLockFallbacks() {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        for display in [screen(frame, safeArea: 32, left: 771.5),
                        screen(frame, safeArea: 32, left: 0, right: 771.5)] {
            let desktop = NotchDisplayLayout(display: display, simulated: true)
            let lock = LockDisplayPolicy.geometry(for: display, simulated: true)
            XCTAssertFalse(desktop.geometry.hasPhysicalNotch)
            XCTAssertFalse(lock.hasPhysicalNotch)
            XCTAssertEqual(desktop.geometry.compact.height, 24)
            XCTAssertEqual(lock.compact.height, 19.5)
            XCTAssertEqual(NotchDisplayLayout(display: display, simulated: false).geometry, lock)
        }
    }

    func testCompactWindowEnclosesHoverLyricsAndDeviceContentWithoutMovingCanvas() {
        let frame = CGRect(x: -1441, y: 200, width: 1441, height: 900)
        let hover = NotchHoverMetrics.scale(inside: true, expanded: false)
        for display in [screen(frame, menuBar: 31), screen(frame, menuBar: 0),
                        screen(frame, safeArea: 34, left: 625, right: 625)] {
            for simulated in [false, true] {
                let layout = NotchDisplayLayout(display: display, simulated: simulated)
                let window = layout.compactWindowFrame
                let canvas = layout.canvasFrame
                XCTAssertTrue(canvas.contains(window))
                XCTAssertEqual(window.midX, canvas.midX)
                XCTAssertEqual(window.maxY, canvas.maxY)
                XCTAssertEqual((window.minX - canvas.minX).rounded(), window.minX - canvas.minX)
                XCTAssertFalse(window.contains(CGPoint(x: frame.midX, y: frame.maxY - 150)))

                let geometry = layout.geometry
                let peek = PresentationMetrics.stationarySize(geometry: geometry, simulated: simulated,
                    liveActivity: .playing, quickPeek: .playing)
                let toast = PresentationMetrics.stationarySize(geometry: geometry, simulated: simulated,
                    notification: .connectedAirPods)
                let contour = NotchContour.stationary(geometry: geometry, simulated: simulated,
                    expanded: false, expandedCorners: false, active: true, visibleHeight: peek.height)
                let wings = max(peek.width + (geometry.hasPhysicalNotch ? 0 : 16), toast.width)
                let shoulders = contour.style == .notch ? 2 * contour.topRadius : 0
                XCTAssertGreaterThan(window.width, (wings + shoulders) * hover.width)
                XCTAssertGreaterThan(window.height, peek.height * hover.height + contour.topInset)
            }
        }
    }

    func testSensorUsesTrackingDimensionsIndependentlyOfRenderingCanvas() {
        let frame = CGRect(x: -1441, y: 200, width: 1441, height: 900)
        let layout = NotchDisplayLayout(display: screen(frame), simulated: false)
        for size in [CGSize.zero, CGSize(width: 0.5, height: 0.75), layout.geometry.compact,
                     layout.geometry.expanded, CGSize(width: 356.25, height: 215.5)] {
            let expected = CGRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height,
                                  width: max(1, size.width), height: max(1, size.height))
            XCTAssertEqual(layout.sensorFrame(size: size), expected)
            XCTAssertEqual(layout.canvasFrame, CGRect(x: -1032.5, y: 780, width: 624, height: 320))
        }
    }
}

import AppKit
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class NotchSurfaceLayoutTests: XCTestCase {
    private func withModel(_ body: (AppModel) throws -> Void) rethrows {
        let suite = "valora.surface-layout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["showLyrics": true], forKey: "referenceSettingsUI")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.title = "Track"
        model.playing = true
        model.duration = 180
        try body(model)
    }

    private func external(simulated: Bool) -> NotchGeometry {
        .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                   auxiliaryRightWidth: nil, menuBarHeight: 24, simulated: simulated)
    }

    private func check(_ layout: NotchSurfaceLayout, size: CGSize, contour: NotchContour,
                       scale: CGSize, line: UInt = #line) {
        XCTAssertEqual(layout.size, size, line: line)
        XCTAssertEqual(layout.contour.style, contour.style, line: line)
        XCTAssertEqual(layout.contour.topRadius, contour.topRadius, line: line)
        XCTAssertEqual(layout.contour.bottomRadius, contour.bottomRadius, line: line)
        XCTAssertEqual(layout.contour.topInset, contour.topInset, line: line)
        let frame = CGRect(x: -912, y: 760, width: 624, height: 320)
        let path = NotchShape(topRadius: contour.topRadius, bottomRadius: contour.bottomRadius,
                              style: contour.style).path(in: CGRect(origin: .zero, size: size))
        for offset in [-size.width / 2 - 2, -size.width / 2 + 1, 0, size.width / 2 - 1, size.width / 2 + 2] {
            for y in [-0.5, 1, size.height / 2, size.height - 0.5, size.height + 0.5] {
                let point = CGPoint(x: frame.midX + offset * scale.width,
                                    y: frame.maxY - contour.topInset - y * scale.height)
                let local = NotchHoverMetrics.localPoint(centeredX: point.x - frame.midX,
                    topY: frame.maxY - point.y - contour.topInset, size: size, scale: scale)
                let hit = WindowCoordinator.containsMouse(point: point, panelFrame: frame,
                    size: layout.size, contour: layout.contour, scale: scale)
                XCTAssertEqual(hit, path.contains(local), "\(point)", line: line)
            }
        }
    }

    func testActiveSurfaceAndPointerUseOriginalContourThroughEveryExpansionPhase() throws {
        try withModel { model in
            let view = NotchView(model: model, settings: model.settings)
            let physical = model.notchGeometry
            for (geometry, simulated) in [(physical, false), (external(simulated: true), true),
                                          (external(simulated: false), false)] {
                model.notchGeometry = geometry
                model.settings.forceSimulatedNotch = simulated
                model.inlineLyricsDisplayEligible = !geometry.hasPhysicalNotch
                @MainActor func verify(line: UInt = #line) {
                    let size = model.visibleSize
                    let contour = NotchContour.stationary(geometry: geometry, simulated: simulated,
                        expanded: model.expanded, expandedCorners: model.presentation.usesExpandedCornerRadius,
                        active: true, visibleHeight: size.height)
                    check(view.surfaceLayout, size: size, contour: contour, scale: model.hoverScale, line: line)
                    check(model.visibleLayout, size: size, contour: contour, scale: model.hoverScale, line: line)
                }
                verify()
                model.isPointerInside = true
                verify()
                let opening = try XCTUnwrap(model.presentation.begin(expanding: true))
                verify()
                model.presentation.revealCorners(generation: opening)
                verify()
                model.presentation.complete(generation: opening)
                model.showsOutputVolume = true
                verify()
                model.expandedShowsMonitor = true
                verify()
                model.expandedShowsMonitor = false
                model.showsOutputVolume = false
                let closing = try XCTUnwrap(model.presentation.begin(expanding: false))
                verify()
                model.presentation.complete(generation: closing)
                model.isPointerInside = false
                verify()
            }
        }
    }

    func testLockSurfaceResamplesItsOwnGeometryAndBothNeutralStages() {
        withModel { model in
            let geometry = external(simulated: false)
            model.settings.forceSimulatedNotch = false
            model.lockScreen.notchGeometry = geometry
            let view = NotchView(model: model, settings: model.settings, allowsDynamic: false, lockSurface: true)
            model.lockScreen.notchMounted = true
            model.lockScreen.isSessionLocked = true
            @MainActor func verify(line: UInt = #line) {
                let size = model.presentationSize(geometry: geometry, simulated: false)
                let contour = NotchContour.stationary(geometry: geometry, simulated: false,
                    expanded: false, expandedCorners: false,
                    active: !model.isLockNeutralGeometry && (model.showsMusicActivity || model.lockScreen.indicator.showsBadge),
                    visibleHeight: size.height)
                check(view.surfaceLayout, size: size, contour: contour, scale: model.hoverScale, line: line)
            }
            model.lockScreen.indicator.beginLocking()
            verify()
            let locking = model.lockScreen.indicator.beginNeutralizing()
            verify()
            XCTAssertTrue(model.lockScreen.indicator.completeLocking(token: locking))
            verify()
            let unlocking = model.lockScreen.indicator.beginUnlocking()
            verify()
            XCTAssertTrue(model.lockScreen.indicator.finishUnlockToRestoring(token: unlocking))
            verify()
        }
    }

    func testPassiveSurfaceKeepsItsOwnCompactSizeWhileActivePlayerExpands() {
        withModel { model in
            let geometry = external(simulated: true)
            model.settings.forceSimulatedNotch = true
            let view = NotchView(model: model, settings: model.settings, compactOnly: true,
                                 geometryOverride: geometry, allowsDynamic: false)
            let size = PresentationMetrics.stationarySize(geometry: geometry, simulated: true,
                expanded: .none, hasOutput: false, notification: .none, liveActivity: .playing,
                quickPeek: .none, tuning: .zero)
            let contour = NotchContour.stationary(geometry: geometry, simulated: true,
                expanded: false, expandedCorners: false, active: true, visibleHeight: size.height)
            let scale = CGSize(width: 1, height: 1)
            check(view.surfaceLayout, size: size, contour: contour, scale: scale)
            model.presentation.begin(expanding: true)
            model.showsOutputVolume = true
            check(view.surfaceLayout, size: size, contour: contour, scale: scale)
        }
    }
}

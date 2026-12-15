import AppKit
import XCTest
@testable import Valora

@MainActor
final class IdleScreenScanTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1000, height: 600)

    private func descriptor(_ id: String, active: Bool = true) -> DisplayDescriptor {
        DisplayDescriptor(id: id, name: id, frame: display, safeAreaTop: 0,
                          auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24,
                          isBuiltIn: id == "laptop", isActive: active)
    }

    func testSingleScreenAndEmptyListNeedNoDescriptors() {
        var descriptions = 0
        let configurations: [[String]] = [[], ["desk"]]
        for screens in configurations {
            for selection in ["Main display", "Built-in display", "display:desk", "display:offline"] {
                let result = ScreenStateMonitor.monitoredScreens(selection, in: screens) { id in
                    descriptions += 1
                    return self.descriptor(id, active: false)
                }
                XCTAssertEqual(result, screens)
            }
        }
        XCTAssertEqual(descriptions, 0)
    }

    func testSelectionAndActivityAreResolvedAgainOnEveryScan() {
        var reads: [String] = []
        var offline = Set<String>()
        func scan(_ selection: String) -> [String] {
            ScreenStateMonitor.monitoredScreens(selection, in: ["desk", "laptop"]) { id in
                reads.append(id)
                return self.descriptor(id, active: !offline.contains(id))
            }
        }
        XCTAssertEqual(scan("display:desk"), ["desk"])
        XCTAssertEqual(scan("Built-in display"), ["laptop"])
        offline = ["desk"]
        XCTAssertEqual(scan("display:desk"), ["laptop"])
        offline = ["desk", "laptop"]
        XCTAssertEqual(scan("display:desk"), ["desk"], "No active screen falls back to the first listed screen")
        offline.removeAll()
        XCTAssertEqual(scan("display:desk"), ["desk"])
        XCTAssertEqual(reads, Array(repeating: ["desk", "laptop"], count: 5).flatMap { $0 })
    }

    private func window(_ number: Int, pid: Int, layer: Int) -> NSDictionary {
        [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
         kCGWindowLayer as String: layer,
         kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1000, "Height": 600]] as NSDictionary
    }

    func testOnePassSkipsResolvedDetectorsAndStopsAfterBothMatches() {
        let windows = [window(1, pid: 50, layer: 0), window(2, pid: 51, layer: 0),
                       window(3, pid: 20, layer: 10), window(4, pid: 52, layer: 0)]
        var visits = 0
        var spaceCalls: [Int] = []
        var pidCalls: [String] = []
        let input = windows.lazy.map { visits += 1; return $0 }
        let state = ScreenStateMonitor.evaluate(windows: input,
            displays: [display], ourPID: 7, processIdentifier: { bundle in
                pidCalls.append(bundle)
                return bundle == "com.apple.WindowManager" ? 20 : 10
            }, spaceTypes: { spaceCalls.append($0); return [4] })
        XCTAssertTrue(state.fullscreen)
        XCTAssertTrue(state.missionControl)
        XCTAssertEqual(visits, 3)
        XCTAssertEqual(spaceCalls, [1])
        XCTAssertEqual(pidCalls, ["com.apple.dock", "com.apple.WindowManager"])
    }

    func testFoundationWindowListRechecksSpaceAndWindowManagerEachTime() {
        let windows = [window(1, pid: 20, layer: 11), window(2, pid: 50, layer: 0)] as NSArray
        var manager = 20
        var spaces: [Int32] = [0]
        func scan() -> ScreenStateMonitor.State {
            ScreenStateMonitor.evaluate(windows: windows, displays: [display], ourPID: 7,
                processIdentifier: { $0 == "com.apple.WindowManager" ? manager : nil },
                spaceTypes: { _ in spaces })
        }
        let first = scan()
        XCTAssertFalse(first.fullscreen)
        XCTAssertTrue(first.missionControl)
        manager = 21
        spaces = []
        let second = scan()
        XCTAssertTrue(second.fullscreen, "A missing Space result still falls back to matching display size")
        XCTAssertFalse(second.missionControl)
    }

    func testInitialHiddenStateAndNotificationChangesUseFreshSamples() {
        let application = NotificationCenter()
        let workspace = NotificationCenter()
        var samples = 0
        var changes = 0
        var state: ScreenStateMonitor.State = (true, false)
        let monitor = ScreenStateMonitor { samples += 1; return state }
        monitor.onStateChange = { changes += 1 }
        monitor.start(application: application, workspace: workspace)
        defer { monitor.stop() }
        XCTAssertEqual(samples, 1)
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(monitor.isFullscreen)
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        XCTAssertEqual(samples, 2)
        XCTAssertEqual(changes, 1)
        state = (false, true)
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertFalse(monitor.isFullscreen)
        XCTAssertTrue(monitor.isMissionControl)
        state = (false, false)
        application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertEqual(samples, 4)
        XCTAssertEqual(changes, 3)
        XCTAssertFalse(monitor.isMissionControl)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        monitor.refresh()
        XCTAssertEqual(samples, 4, "The post-wake suppression interval still applies")
    }
}

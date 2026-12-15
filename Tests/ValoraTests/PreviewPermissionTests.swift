import XCTest
@testable import Valora

@MainActor
final class PreviewPermissionTests: XCTestCase {
    @MainActor
    private final class CountingCalendar: CalendarAuthorizationProviding {
        private(set) var reads = 0
        var status: CalendarAccess {
            reads += 1
            return .denied
        }

        func requestFullAccess(_ completion: @escaping @MainActor (CalendarAccess) -> Void) {
            XCTFail("Refreshing permissions must never prompt for access")
        }
    }

    func testInjectedSnapshotSkipsCalendarReadsOnActivation() {
        let source = CountingCalendar()
        let permissions = AppPermissions(bluetooth: .authorized, loginItem: .notRegistered,
                                         calendar: .fullAccess, calendarProvider: source)
        XCTAssertEqual(source.reads, 0)
        permissions.refresh()
        XCTAssertEqual(source.reads, 0)
        XCTAssertEqual(permissions.calendar, .fullAccess)
    }

    func testExplicitRefreshSourceStillUpdatesAllThreePermissions() {
        let source = CountingCalendar()
        var refreshes = 0
        let permissions = AppPermissions(bluetooth: .authorized, loginItem: .notRegistered,
                                         calendar: .fullAccess, calendarProvider: source,
                                         refreshStateProvider: {
                                             refreshes += 1
                                             return (.restricted, .requiresApproval)
                                         })
        permissions.refresh()
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(source.reads, 1)
        XCTAssertEqual(permissions.bluetooth, .restricted)
        XCTAssertEqual(permissions.loginItem, .requiresApproval)
        XCTAssertEqual(permissions.calendar, .denied)
    }

    func testPreviewAllowsBluetoothAndCalendarWithoutPendingRequests() {
        let permissions = AppPermissions.preview()
        XCTAssertEqual(permissions.bluetooth, .authorized)
        XCTAssertEqual(permissions.calendar, .fullAccess)
        var enabled: [String] = []
        permissions.beginBluetoothEnable { enabled.append("bluetooth") }
        permissions.beginCalendarEnable { enabled.append("calendar") }
        permissions.refresh()
        XCTAssertEqual(enabled, ["bluetooth", "calendar"])
        XCTAssertFalse(permissions.bluetoothEnablePending)
        XCTAssertFalse(permissions.calendarEnablePending)
        XCTAssertNil(permissions.message)
    }

    func testPreviewLoginSurvivesActivationButIsLocalToOnePreview() {
        let delegate = AppDelegate(arguments: ["Valora", "--preview-settings"])
        XCTAssertEqual(delegate.startupMode, .previewSettings)
        let permissions = delegate.appPermissions
        XCTAssertEqual(permissions.loginItem, .notRegistered)
        var completions = 0
        permissions.beginLoginEnable { completions += 1 }
        permissions.refresh()
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(permissions.loginItem, .enabled)
        XCTAssertFalse(permissions.loginEnablePending)
        XCTAssertEqual(AppPermissions.preview().loginItem, .notRegistered)
        permissions.disableLoginItem()
        permissions.refresh()
        XCTAssertEqual(permissions.loginItem, .notRegistered)
        XCTAssertEqual(completions, 1)
        XCTAssertNil(permissions.message)
    }
}

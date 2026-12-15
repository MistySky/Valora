import Combine
import XCTest
@testable import Valora

@MainActor
final class TrackChangeSpy: TrackChangeReceiving {
    var received: [String?] = []
    func handleTrackChanged(_ identity: String?) { received.append(identity) }
}

@MainActor
final class RuntimeRegressionTests: XCTestCase {
    func testDiagnosticWithNoDisplayIsSerializableAndExcludesMetadata() throws {
        let suite = "valora.diagnostic." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: prefs))
        model.title = "test-private-track"
        model.output.name = "test-private-device"
        let fields = AppDelegate.diagnosticFields(model: model, panel: nil)
        XCTAssertEqual(fields["panelVisible"] as? Bool, false)
        XCTAssertTrue(fields["panelSharingType"] is NSNull)
        XCTAssertEqual(fields["outputNamePresent"] as? Bool, true)
        let json = try JSONSerialization.data(withJSONObject: fields)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("test-private"))
    }

    func testTerminationBeforeLaunchDoesNotLoadControllersOrAllowLateLaunch() {
        let delegate = AppDelegate(arguments: ["Valora", "--preview-settings"])
        let notification = Notification(name: Notification.Name("test"))
        XCTAssertFalse(delegate.modelWasLoaded)
        delegate.applicationWillTerminate(notification)
        delegate.applicationWillTerminate(notification)
        delegate.applicationDidFinishLaunching(notification)
        XCTAssertFalse(delegate.modelWasLoaded)
    }

    func testUnstartedWindowCoordinatorDoesNotNeedItsModelDuringDestruction() throws {
        let suite = "valora.retired-window." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        var model: AppModel? = AppModel(settings: RevivalSettings(defaults: prefs))
        weak let previous = model
        let coordinator = WindowCoordinator(try XCTUnwrap(model), displayProvider: { [] })
        withExtendedLifetime(coordinator) {
            model = nil
            XCTAssertNil(previous)
        }
    }

    func testActiveCalendarSubscriptionDeliversTheCommittedValue() async {
        let permissions = AppPermissions.preview()
        var delivered: [CalendarAccess] = []
        let token = CalendarAuthorizationRefresh.subscribe(permissions) { delivered.append(permissions.calendar) }
        defer { token.cancel() }
        permissions.verificationSet(calendar: .denied)
        XCTAssertTrue(delivered.isEmpty)
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { finished.resume() }
        }
        XCTAssertEqual(delivered.last, .denied)
    }

    func testReleasingUnstartedCoordinatorPreservesReplacementRoute() throws {
        let suite = "valora.route." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = AppModel(settings: RevivalSettings(defaults: prefs))
        var old: WindowCoordinator? = WindowCoordinator(model, displayProvider: { [] })
        weak let released = old
        let current = TrackChangeSpy()
        model.trackChangeReceiver = current
        old = nil
        XCTAssertNil(released)
        model.trackChangeReceiver?.handleTrackChanged("new")
        XCTAssertEqual(current.received, ["new"])
    }

    func testCancellingCalendarSubscriptionRetiresQueuedDelivery() async {
        let permissions = AppPermissions(bluetooth: .authorized, loginItem: .notRegistered, calendar: .denied)
        var callbacks = 0
        let token = CalendarAuthorizationRefresh.subscribe(permissions) { callbacks += 1 }
        token.cancel()
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { finished.resume() }
        }
        XCTAssertEqual(callbacks, 0)
    }
}

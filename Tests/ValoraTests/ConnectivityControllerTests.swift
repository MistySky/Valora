import Combine
import XCTest
@testable import Valora
@testable import ReferenceCore

@MainActor
private final class TestSound: LowBatterySoundPlaying {
    var plays = 0
    var stops = 0
    func playLowBattery() { plays += 1 }
    func stopLowBattery() { stops += 1 }
}

private actor EventCountingSource: ConnectedAudioSource {
    private(set) var calls = 0
    private let duringFirstRead: @MainActor @Sendable () -> Void

    init(duringFirstRead: @escaping @MainActor @Sendable () -> Void) {
        self.duringFirstRead = duringFirstRead
    }

    func snapshot() async -> ConnectedAudioSnapshot {
        calls += 1
        let number = calls
        if number == 1 { await duringFirstRead() }
        return ConnectedAudioSnapshot(devices: [], output: "Output \(number)")
    }
}

@MainActor
private final class SuspendedDeviceSource: ConnectedAudioSource {
    let started = XCTestExpectation(description: "Device read entered")
    let returned = XCTestExpectation(description: "Device read returned")
    private var reply: CheckedContinuation<ConnectedAudioSnapshot, Never>?

    func snapshot() async -> ConnectedAudioSnapshot {
        defer { returned.fulfill() }
        return await withCheckedContinuation { continuation in
            reply = continuation
            started.fulfill()
        }
    }

    func finish(with snapshot: ConnectedAudioSnapshot) {
        reply?.resume(returning: snapshot)
        reply = nil
    }
}

private actor DelayedSource: ConnectedAudioSource {
    private(set) var calls = 0
    private let snapshots: [[AudioDevice]]
    private let delay: UInt64
    init(devices: [AudioDevice], delay: UInt64 = 200_000_000) {
        snapshots = [devices]
        self.delay = delay
    }
    init(snapshots: [[AudioDevice]], delay: UInt64 = 200_000_000) {
        self.snapshots = snapshots
        self.delay = delay
    }
    func snapshot() async -> ConnectedAudioSnapshot {
        calls += 1
        let index = min(calls - 1, snapshots.count - 1)
        try? await Task.sleep(nanoseconds: delay)
        return ConnectedAudioSnapshot(devices: snapshots[index], output: "QA output")
    }
    func callCount() -> Int { calls }
}

@MainActor
final class ConnectivityControllerTests: XCTestCase {
    private func model() -> AppModel {
        let defaults = UserDefaults(suiteName: "com.wangqing.valora.connectivity.\(UUID().uuidString)")!
        let settings = RevivalSettings(defaults: defaults)
        settings.bluetoothEnabled = true
        let model = AppModel(settings: settings)
        return model
    }

    private func device(_ id: String, battery: Int? = 80,
                        modelUID: String = "2014 4c") -> AudioDevice {
        AudioDevice(id: id, name: "AirPods \(id)", left: battery, right: battery,
                    single: nil, active: true, isAirPods: true, modelUID: modelUID)
    }

    private func checkEventReads(duringRead: Bool, expectedReads: Int) async {
        let model = model()
        let events = ConnectivitySystemEvents(registerConnection: { _, _ in nil },
                                              observeAudio: { _, _ in nil })
        let source = EventCountingSource {
            if duringRead {
                events.onChange?()
                events.onChange?()
            }
        }
        let controller = ConnectivityController(model, source: source, sound: TestSound(), systemEvents: events)
        controller.start(polling: false)
        defer { controller.stop() }
        let delivered = XCTestExpectation(description: "Only current device data is published")
        var outputs: [String] = []
        let token = model.connection.$outputName.dropFirst().sink { output in
            outputs.append(output)
            delivered.fulfill()
        }
        defer { token.cancel() }
        events.onConnect?("fixture")
        if !duringRead { events.onChange?() }
        let result = await XCTWaiter.fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(result, .completed)
        let reads = await source.calls
        XCTAssertEqual(reads, expectedReads)
        XCTAssertEqual(outputs, ["Output \(expectedReads)"])
    }

    func testEventsBeforeDeviceReadShareOneSnapshot() async {
        await checkEventReads(duringRead: false, expectedReads: 1)
    }

    func testEventsDuringDeviceReadDiscardStaleSnapshotAndRefreshOnce() async {
        await checkEventReads(duringRead: true, expectedReads: 2)
    }

    func testCoalescedEventCannotUseARevokedGrantOrBlockLaterReads() async {
        let model = model()
        let events = ConnectivitySystemEvents(registerConnection: { _, _ in nil },
                                              observeAudio: { _, _ in nil })
        let source = EventCountingSource {}
        var allowed = true
        let denied = XCTestExpectation(description: "Queued events check the current grant")
        let controller = ConnectivityController(model, source: source, sound: TestSound(),
            systemEvents: events, authorizationGate: {
                if !allowed { denied.fulfill() }
                return allowed
            })
        controller.start(polling: false)
        defer { controller.stop() }
        events.onConnect?("fixture")
        events.onChange?()
        allowed = false
        let checked = await XCTWaiter.fulfillment(of: [denied], timeout: 2)
        XCTAssertEqual(checked, .completed)
        let reads = await source.calls
        XCTAssertEqual(reads, 0)

        let delivered = XCTestExpectation(description: "Future reads are still possible")
        let token = model.connection.$outputName.dropFirst().sink { _ in delivered.fulfill() }
        defer { token.cancel() }
        allowed = true
        controller.refresh()
        let result = await XCTWaiter.fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(model.connection.outputName, "Output 1")
    }

    func testFirstSnapshotIsBaselineAndNewConnectionArrivesOnce() {
        let model = model()
        let sound = TestSound()
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(), sound: sound)
        controller.start(polling: false)
        let first = device("first")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [first], output: "out"))
        XCTAssertNil(model.connection.toast, "existing device must not become a new arrival")
        let second = device("second")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [first, second], output: "out"))
        XCTAssertEqual(model.connection.toast?.id, "second")
        let generation = model.connection.arrivalGeneration
        controller.verificationApply(ConnectedAudioSnapshot(devices: [first, second], output: "out"))
        XCTAssertEqual(model.connection.arrivalGeneration, generation)
        controller.stop()
    }

    func testLateMetadataUpdatesToastWithoutReplay() {
        let model = model()
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(), sound: TestSound())
        controller.start(polling: false)
        let base = device("base")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [base], output: "out"))
        var second = device("second")
        second.modelUID = "2014 4c"
        controller.verificationApply(ConnectedAudioSnapshot(devices: [base, second], output: "out"))
        XCTAssertEqual(model.connection.toast?.id, "second")
        let arrival = model.connection.arrivalGeneration
        second.modelUID = "2013 4c"
        second.left = 70
        controller.verificationApply(ConnectedAudioSnapshot(devices: [base, second], output: "out"))
        XCTAssertEqual(model.connection.toast?.movie, "airpods-3")
        XCTAssertEqual(model.connection.arrivalGeneration, arrival)
        controller.stop()
    }

    func testFirstLowSnapshotDoesNotAlertOrSound() {
        let model = model()
        let sound = TestSound()
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(), sound: sound)
        controller.start(polling: false)
        let low = device("first-low", battery: 10)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [low], output: "out"))
        XCTAssertNil(model.connection.toast)
        XCTAssertEqual(sound.plays, 0)
        controller.stop()
    }

    func testLateEarbudPercentagesFillInTheArrivalWithoutFalseLowBatteryOrReplay() throws {
        let model = model()
        let sound = TestSound()
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(), sound: sound)
        controller.start(polling: false)
        defer { controller.stop() }
        controller.verificationApply(ConnectedAudioSnapshot(devices: [], output: "speaker"))
        var buds = device("buds", battery: nil)
        buds.modelUID = ""
        buds.single = 0
        controller.verificationApply(ConnectedAudioSnapshot(devices: [buds], output: "headphones"))
        let first = try XCTUnwrap(model.connection.toast)
        XCTAssertNil(first.battery)
        let generation = model.connection.arrivalGeneration

        buds.productID = 0x2013
        buds.left = 87
        buds.right = 85
        controller.verificationApply(ConnectedAudioSnapshot(devices: [buds], output: "headphones"))
        XCTAssertEqual(model.connection.toast?.battery, 85)
        XCTAssertEqual(model.connection.arrivalGeneration, generation)
        XCTAssertFalse(model.connection.lowBattery)
        XCTAssertEqual(sound.plays, 0)
    }

    func testLowBatteryEdgeAndZeroVersusNil() {
        let model = model()
        let sound = TestSound()
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(), sound: sound)
        controller.start(polling: false)
        let high = device("low", battery: 50, modelUID: "2013 4c")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [high], output: "out"))
        XCTAssertEqual(sound.plays, 0)
        let low = device("low", battery: 20, modelUID: "2013 4c")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [low], output: "out"))
        XCTAssertTrue(model.connection.lowBattery)
        XCTAssertEqual(sound.plays, 1)
        let zero = device("low", battery: 0, modelUID: "2013 4c")
        XCTAssertEqual(zero.battery, 0)
        let missing = AudioDevice(id: "missing", name: "AirPods", left: nil, right: nil,
                                  single: nil, active: false, isAirPods: true)
        XCTAssertNil(missing.battery)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [zero], output: "out"))
        XCTAssertEqual(sound.plays, 1, "0 is below threshold but must not repeat the edge alert")
        controller.stop()
        XCTAssertGreaterThanOrEqual(sound.stops, 1, "controller stop must stop an active alert sound")
    }

    func testSwitchOffClearsToastAndRejectsLateSnapshot() async {
        let model = model()
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(), sound: TestSound())
        controller.start(polling: false)
        let base = device("base")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [base], output: "out"))
        let new = device("new")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [base, new], output: "out"))
        XCTAssertEqual(model.connection.toast?.id, "new")
        model.settings.bluetoothEnabled = false
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertNil(model.connection.toast)
        XCTAssertTrue(model.connection.devices.isEmpty)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [new], output: "out"))
        XCTAssertNil(model.connection.toast, "late result after switch-off must be ignored")
        controller.stop()
    }

    func testSwitchOffStopsSoundAndPreventsFurtherPlayback() async {
        let model = model()
        let sound = TestSound()
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(), sound: sound)
        controller.start(polling: false)
        let base = device("base", battery: 50)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [base], output: "out"))
        let low = device("base", battery: 20)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [low], output: "out"))
        XCTAssertEqual(sound.plays, 1)
        model.settings.bluetoothEnabled = false
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertGreaterThanOrEqual(sound.stops, 1)
        controller.verificationApply(ConnectedAudioSnapshot(devices: [low], output: "out"))
        XCTAssertEqual(sound.plays, 1)
        controller.stop()
    }

    func testStopRemovesSettingSubscriptionAndQueuedEnable() async {
        let model = model()
        let source = DelayedSource(devices: [device("never")], delay: 10_000_000)
        let controller = ConnectivityController(model, source: source, sound: TestSound())
        controller.start(polling: false)
        controller.stop()
        model.settings.bluetoothEnabled = false
        model.settings.bluetoothEnabled = true
        try? await Task.sleep(nanoseconds: 200_000_000)
        let calls = await source.callCount()
        XCTAssertEqual(calls, 0, "a stopped controller must not restart from queued setting events")
    }

    func testStoppedControllerReleasesBeforeDeviceReadReturns() async {
        let model = model()
        let source = SuspendedDeviceSource()
        var controller: ConnectivityController? = ConnectivityController(model, source: source, sound: TestSound())
        weak let owner = controller
        controller?.start(polling: false)
        controller?.refresh()
        let started = await XCTWaiter.fulfillment(of: [source.started], timeout: 2)
        XCTAssertEqual(started, .completed)
        controller?.stop()
        controller = nil
        XCTAssertNil(owner, "a blocked device read must not keep the controller alive")

        let output = model.connection.outputName
        source.finish(with: ConnectedAudioSnapshot(devices: [device("late")], output: "Late output"))
        let returned = await XCTWaiter.fulfillment(of: [source.returned], timeout: 2)
        XCTAssertEqual(returned, .completed)
        XCTAssertEqual(model.connection.outputName, output)
        XCTAssertTrue(model.connection.devices.isEmpty)
        XCTAssertNil(model.connection.toast)
    }

    func testLateSourceAcrossStopStartCannotReopenOldToast() async {
        let model = model()
        let source = DelayedSource(devices: [device("stale")], delay: 150_000_000)
        let controller = ConnectivityController(model, source: source, sound: TestSound())
        controller.start(polling: false)
        controller.refresh()
        try? await Task.sleep(nanoseconds: 30_000_000)
        controller.stop()
        controller.start(polling: false)
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(model.connection.toast, "a source result from the previous generation must not show")
        controller.stop()
    }

    func testStopThenStartReestablishesBaselineWithoutToast() {
        let model = model()
        let source = EmptyConnectivitySource()
        let controller = ConnectivityController(model, source: source, sound: TestSound())
        controller.start(polling: false)
        controller.stop()
        controller.start(polling: false)
        let base = device("base")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [base], output: "out"))
        XCTAssertNil(model.connection.toast)
        let fresh = device("fresh")
        controller.verificationApply(ConnectedAudioSnapshot(devices: [base, fresh], output: "out"))
        XCTAssertEqual(model.connection.toast?.id, "fresh")
        controller.stop()
    }

    func testLateSourceResultAfterSwitchOffIsIgnored() async {
        let model = model()
        let source = DelayedSource(devices: [device("late")], delay: 250_000_000)
        let controller = ConnectivityController(model, source: source, sound: TestSound())
        controller.start(polling: false)
        controller.refresh()
        try? await Task.sleep(nanoseconds: 40_000_000)
        model.settings.bluetoothEnabled = false
        try? await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertNil(model.connection.toast)
        XCTAssertTrue(model.connection.devices.isEmpty)
        controller.stop()
    }

    func testQueryIsBoundedToOneAndStaleResultIsIgnored() async {
        let model = model()
        let base = device("base")
        let source = DelayedSource(snapshots: [
            [base],
            [base, device("delayed")]
        ])
        let controller = ConnectivityController(model, source: source, sound: TestSound())
        controller.start(polling: false)
        controller.refresh()
        controller.refresh()
        try? await Task.sleep(nanoseconds: 50_000_000)
        let firstCallCount = await source.callCount()
        XCTAssertEqual(firstCallCount, 1, "a second poll must not start a concurrent query")
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(model.connection.toast, nil, "the first source read is still baseline")
        controller.refresh()
        try? await Task.sleep(nanoseconds: 300_000_000)
        let secondCallCount = await source.callCount()
        XCTAssertEqual(secondCallCount, 2)
        XCTAssertEqual(model.connection.toast?.id, "delayed")
        controller.stop()
    }
}

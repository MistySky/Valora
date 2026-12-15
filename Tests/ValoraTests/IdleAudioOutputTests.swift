import CoreAudio
import XCTest
@testable import Valora

@MainActor
final class IdleAudioOutputTests: XCTestCase {
    @MainActor
    private final class Pending: AudioWriteTask {
        var cancelled = false
        let run: @MainActor () -> Void
        init(_ run: @escaping @MainActor () -> Void) { self.run = run }
        func cancel() { cancelled = true }
    }

    @MainActor
    private final class Fixture: AudioWriteScheduling {
        let suite = "valora.idle-output." + UUID().uuidString
        let model: AppModel
        var id: UInt32 = 40
        var channels: [UInt32] = [1, 2]
        var volume = 0.25
        var port = "Speaker"
        var reads = 0
        var writes: [Double] = []
        var pending: Pending?
        var afterRead: (() -> Void)?
        var rejectChannel: UInt32?
        var attempts = 0
        var listeners: [Int: (id: UInt32, address: AudioObjectPropertyAddress,
                              fire: AudioOutputEvents.Handler)] = [:]

        init() {
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(true, forKey: "enableNowPlaying")
            model = AppModel(settings: RevivalSettings(defaults: defaults))
        }

        func makeController() -> AudioOutputController {
            let events = AudioOutputEvents { [self] object, address, _, fire in
                attempts += 1
                if address.mSelector == kAudioDevicePropertyVolumeScalar,
                   rejectChannel == address.mElement { return nil }
                let token = attempts
                listeners[token] = (object, address, fire)
                return { [weak self] in self?.listeners[token] = nil }
            }
            return AudioOutputController(model, volumeWriter: { [self] _, level in
                writes.append(level)
                volume = level
                return true
            }, muteWriter: { _, _ in true }, scheduler: self,
               readOutput: { [self] in snapshot() }, events: events)
        }

        func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AudioWriteTask {
            let task = Pending(action)
            pending = task
            return task
        }

        func snapshot() -> [AnyHashable: Any] {
            reads += 1
            defer { afterRead?() }
            guard id != 0 else { return [:] }
            // Use NSNumber, as in the native NSDictionary returned by the bridge.
            return ["deviceID": NSNumber(value: id), "uid": "device-\(id)", "name": "Same name",
                    "channels": channels.map { NSNumber(value: $0) }, "volume": volume,
                    "port": port, "canMute": true, "canSetVolume": !channels.isEmpty]
        }

        func handler(_ selector: AudioObjectPropertySelector, element: UInt32 = 0) throws -> AudioOutputEvents.Handler {
            try XCTUnwrap(listeners.values.first {
                $0.address.mSelector == selector && $0.address.mElement == element
            }?.fire)
        }

        isolated deinit { model.settings.defaults.removePersistentDomain(forName: suite) }
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
    }

    func testInjectedReaderWithoutListenersOrWritersStaysOnTheFixture() throws {
        let f = Fixture()
        let audio = AudioOutputController(f.model, scheduler: f, readOutput: { f.snapshot() })
        audio.start()
        defer { audio.stop() }
        XCTAssertEqual(f.reads, 1)
        XCTAssertEqual(audio.pollInterval, 0.5)
        audio.setVolume(0.6, expectedUID: f.model.output.uid)
        let write = try XCTUnwrap(f.pending)
        write.run()
        let reconcile = try XCTUnwrap(f.pending)
        XCTAssertFalse(write === reconcile)
        reconcile.run()
        XCTAssertEqual(f.model.output.volume, f.volume)
        XCTAssertEqual(f.reads, 2)
        audio.toggleMute()
        XCTAssertEqual(f.reads, 3)
        XCTAssertFalse(f.model.output.muted)
    }

    func testIdleUsesActualChannelsAndCombinesChangesWithoutLosingLastAudible() async throws {
        let f = Fixture()
        let audio = f.makeController()
        audio.start()
        defer { audio.stop() }
        audio.start()
        XCTAssertEqual(f.reads, 2, "One initial read and a check after binding")
        XCTAssertEqual(audio.pollInterval, 30)
        let channels = f.listeners.values.filter { $0.address.mSelector == kAudioDevicePropertyVolumeScalar }
        XCTAssertEqual(channels.map { $0.address.mElement }.sorted(), [1, 2])
        XCTAssertTrue(channels.allSatisfy { $0.id == 40 && $0.address.mScope == kAudioDevicePropertyScopeOutput })
        f.volume = 0.7
        try f.handler(kAudioDevicePropertyVolumeScalar, element: 1)()
        try f.handler(kAudioDevicePropertyVolumeScalar, element: 2)()
        try f.handler(kAudioDevicePropertyMute)()
        await drainMainQueue()
        XCTAssertEqual(f.reads, 3)
        XCTAssertEqual(f.model.output.volume, 0.7)
        f.volume = 0
        try f.handler(kAudioDevicePropertyVolumeScalar, element: 1)()
        audio.refresh() // Opening the controls consumes the queued refresh.
        await drainMainQueue()
        XCTAssertEqual(f.reads, 4)
        audio.toggleMute()
        XCTAssertEqual(f.writes, [0.7])
        XCTAssertEqual(f.model.output.volume, 0.7)
    }

    func testVisibleDesktopAndLockCardRetainTheOriginalCadence() async throws {
        let f = Fixture()
        let audio = f.makeController()
        audio.start()
        defer { audio.stop() }
        f.volume = 0.6 // Simulate an event the driver did not deliver.
        f.model.presentation.begin(expanding: true)
        XCTAssertEqual(audio.pollInterval, 0.5)
        await drainMainQueue()
        XCTAssertEqual(f.model.output.volume, 0.6)
        let token = try XCTUnwrap(f.model.presentation.begin(expanding: false))
        XCTAssertEqual(audio.pollInterval, 0.5)
        f.model.presentation.complete(generation: token)
        XCTAssertEqual(audio.pollInterval, 30)
        f.model.lockScreen.musicCardVisible = true
        XCTAssertEqual(audio.pollInterval, 0.5)
        f.model.lockScreen.musicCardVisible = false
        XCTAssertEqual(audio.pollInterval, 30)
    }

    func testDragSuppressesEchoesButRebindCancelsWritesAndRetiresOldCallbacks() async throws {
        let f = Fixture()
        let audio = f.makeController()
        audio.start()
        defer { audio.stop() }
        let oldLevel = try f.handler(kAudioDevicePropertyVolumeScalar, element: 1)
        audio.setVolume(0.9, expectedUID: f.model.output.uid)
        let write = try XCTUnwrap(f.pending)
        oldLevel()
        try f.handler(kAudioDevicePropertyMute)()
        await drainMainQueue()
        XCTAssertEqual(f.reads, 2)
        XCTAssertEqual(f.model.output.volume, 0.9)
        f.id = 55
        f.channels = [0]
        try f.handler(kAudioHardwarePropertyDefaultOutputDevice)()
        try f.handler(kAudioHardwarePropertyDevices)()
        await drainMainQueue()
        XCTAssertEqual(f.reads, 4)
        XCTAssertEqual(f.model.output.uid, "device-55")
        XCTAssertTrue(write.cancelled)
        write.run()
        XCTAssertTrue(f.writes.isEmpty)
        oldLevel()
        await drainMainQueue()
        XCTAssertEqual(f.reads, 4)
        XCTAssertFalse(f.listeners.values.contains { $0.id == 40 })
        let current = try f.handler(kAudioDevicePropertyVolumeScalar)
        current()
        f.model.settings.nowPlayingEnabled = false
        XCTAssertNil(audio.pollInterval)
        XCTAssertTrue(f.listeners.isEmpty)
        f.model.settings.nowPlayingEnabled = true
        current()
        await drainMainQueue()
        XCTAssertEqual(f.reads, 6)
    }

    func testRegistrationRaceUsesSecondSnapshotAndRetriesOnFastPoll() throws {
        let f = Fixture()
        f.afterRead = { [weak f] in f?.id = 60 }
        let audio = f.makeController()
        audio.start()
        defer { audio.stop() }
        XCTAssertEqual(f.reads, 2)
        XCTAssertEqual(f.model.output.uid, "device-60")
        XCTAssertTrue(f.listeners.isEmpty)
        XCTAssertEqual(audio.pollInterval, 0.5)
        audio.refresh()
        XCTAssertEqual(audio.pollInterval, 30)
        XCTAssertTrue(f.listeners.values.contains { $0.id == 60 })
    }

    func testFailedChannelRegistrationRollsBackAndNoDeviceKeepsPolling() {
        let f = Fixture()
        f.rejectChannel = 2
        let audio = f.makeController()
        audio.start()
        defer { audio.stop() }
        XCTAssertEqual(audio.pollInterval, 0.5)
        XCTAssertTrue(f.listeners.isEmpty)
        let attempts = f.attempts
        XCTAssertGreaterThan(attempts, 0)
        audio.refresh()
        XCTAssertEqual(f.attempts, attempts)
        f.id = 0
        audio.refresh()
        XCTAssertEqual(audio.pollInterval, 0.5)
        XCTAssertEqual(f.model.output.uid, "")
        f.id = 41
        f.rejectChannel = nil
        audio.refresh()
        XCTAssertEqual(audio.pollInterval, 30)
    }

    func testServiceRestartAndPortChangeRebindEvenWithUnchangedDeviceID() async throws {
        let f = Fixture()
        let audio = f.makeController()
        audio.start()
        let oldName = try f.handler(kAudioObjectPropertyName)
        let count = f.listeners.count
        f.port = "Headphones"
        try f.handler(kAudioDevicePropertyDataSource)()
        try f.handler(kAudioHardwarePropertyServiceRestarted)()
        await drainMainQueue()
        XCTAssertEqual(f.attempts, 2 * count)
        XCTAssertEqual(f.listeners.count, count)
        XCTAssertEqual(f.model.output.port, f.port)
        oldName()
        await drainMainQueue()
        XCTAssertEqual(f.reads, 4)
        audio.stop()
        XCTAssertTrue(f.listeners.isEmpty)
        XCTAssertNil(audio.pollInterval)
    }
}

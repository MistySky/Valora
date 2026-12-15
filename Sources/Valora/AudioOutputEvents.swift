import CoreAudio
import Foundation

/// Observe exactly the output and volume channels used by ARAudioOutputSnapshot.
/// Every registration is owned by one generation, including system listeners.
@MainActor
final class AudioOutputEvents {
    enum Change { case level, route, topology }
    enum Binding { case installed, current, unavailable }

    typealias Handler = @MainActor @Sendable () -> Void
    typealias Listen = @MainActor (AudioObjectID, AudioObjectPropertyAddress, Bool,
                                   @escaping Handler) -> (() -> Void)?

    private struct Device: Equatable {
        let id: AudioDeviceID
        let uid: String
        let channels: [UInt32]
        let canMute: Bool

        init?(_ snapshot: [AnyHashable: Any]) {
            guard let id = snapshot["deviceID"] as? UInt32, id != kAudioObjectUnknown,
                  let uid = snapshot["uid"] as? String, !uid.isEmpty,
                  let channels = snapshot["channels"] as? [UInt32],
                  let canSetVolume = snapshot["canSetVolume"] as? Bool,
                  canSetVolume == !channels.isEmpty else { return nil }
            self.id = id
            self.uid = uid
            self.channels = channels
            self.canMute = snapshot["canMute"] as? Bool ?? false
        }
    }

    private let listen: Listen
    private var removals: [() -> Void] = []
    private var generation: UInt64 = 0
    private var device: Device?
    private var retryAt: TimeInterval = 0

    init(listen: @escaping Listen = AudioOutputEvents.observe) {
        self.listen = listen
    }

    func matches(_ snapshot: [AnyHashable: Any]) -> Bool {
        device != nil && !removals.isEmpty && device == Device(snapshot)
    }

    func bind(_ snapshot: [AnyHashable: Any], onChange: @escaping @MainActor (Change) -> Void) -> Binding {
        guard let next = Device(snapshot) else {
            if device != nil { stop() }
            return .unavailable
        }
        if device == next {
            if !removals.isEmpty { return .current }
            if ProcessInfo.processInfo.systemUptime < retryAt { return .unavailable }
        }
        stop()
        let current = generation
        func add(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ change: Change,
                 output: Bool = false, element: UInt32 = kAudioObjectPropertyElementMain,
                 required: Bool = true) -> Bool {
            let address = AudioObjectPropertyAddress(mSelector: selector,
                mScope: output ? kAudioDevicePropertyScopeOutput : kAudioObjectPropertyScopeGlobal,
                mElement: element)
            guard let remove = listen(id, address, required, { [weak self] in
                guard self?.generation == current else { return }
                onChange(change)
            }) else { return false }
            removals.append(remove)
            return true
        }

        let system = AudioObjectID(kAudioObjectSystemObject)
        let id = next.id
        guard add(system, kAudioHardwarePropertyDefaultOutputDevice, .topology),
              add(system, kAudioHardwarePropertyDevices, .topology),
              add(system, kAudioHardwarePropertyServiceRestarted, .topology),
              add(id, kAudioObjectPropertyName, .route),
              add(id, kAudioDevicePropertyDeviceIsAlive, .topology),
              add(id, kAudioObjectPropertyControlList, .topology, required: false),
              add(id, kAudioDevicePropertyStreamConfiguration, .topology, output: true),
              add(id, kAudioDevicePropertyModelUID, .route, required: false),
              add(id, kAudioDevicePropertyTransportType, .route, required: false),
              add(id, kAudioDevicePropertyDataSource, .topology, output: true, required: false),
              add(id, kAudioDevicePropertyMute, .level, output: true, required: next.canMute),
              next.channels.allSatisfy({
                  add(id, kAudioDevicePropertyVolumeScalar, .level, output: true, element: $0)
              }) else {
            // A driver can reject individual properties. Keep the fast poll
            // and avoid repeatedly rebuilding a partial set every half second.
            stop()
            device = next
            retryAt = ProcessInfo.processInfo.systemUptime + 30
            return .unavailable
        }
        device = next
        return .installed
    }

    func stop() {
        generation &+= 1
        for remove in removals { remove() }
        removals.removeAll()
        device = nil
        retryAt = 0
    }

    isolated deinit { stop() }

    private static func observe(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress,
                                _ required: Bool, _ handler: @escaping Handler) -> (() -> Void)? {
        var address = property
        if !required, !AudioObjectHasProperty(id, &address) { return {} }
        // Targeted property listeners run on our main queue. No I/O-thread
        // properties (device running or processor overload) are observed.
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        guard AudioObjectAddPropertyListenerBlock(id, &address, .main, block) == noErr else {
            return nil
        }
        return {
            _ = AudioObjectRemovePropertyListenerBlock(id, &address, .main, block)
        }
    }
}

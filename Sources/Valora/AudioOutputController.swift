import AppKit
import Combine
import NativeBridge
import Observation
import ReferenceCore

@MainActor
protocol AudioWriteTask: AnyObject {
    func cancel()
}

@MainActor
protocol AudioWriteScheduling: AnyObject {
    func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AudioWriteTask
}

@MainActor
private final class DispatchAudioWriteTask: AudioWriteTask {
    private let item: DispatchWorkItem
    init(_ item: DispatchWorkItem) { self.item = item }
    func cancel() { item.cancel() }
}

@MainActor
private final class DispatchAudioWriteScheduler: AudioWriteScheduling {
    func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AudioWriteTask {
        let item = DispatchWorkItem {
            MainActor.assumeIsolated { action() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
        return DispatchAudioWriteTask(item)
    }
}

struct AudioOutputState: Equatable {
    var uid = "", name = "", modelUID = "", kind = "", port = ""
    var volume = 0.0
    var muted = false, canMute = false, canSetVolume = false
    var effectivelyMuted: Bool { muted || volume <= 0 }
    var volumeButtonSymbol: String { effectivelyMuted ? "speaker.slash.fill" : "speaker.wave.1.fill" }
    var route: AudioOutputRoute {
        AudioOutputRoute(uid: uid, name: name, modelUID: modelUID, kind: kind, port: port)
    }
}

/// The output button needs device identity and appearance, never slider feedback.
struct AudioOutputRoute: Equatable {
    let uid, name, modelUID, kind, port: String

    var symbol: String {
        if let model = AirPodsModel.identify(modelUID: modelUID) {
            if NSImage(systemSymbolName: model.symbol, accessibilityDescription: nil) != nil { return model.symbol }
            return model.fallbackSymbol ?? "airpods"
        }
        let text = (name + " " + port).lowercased()
        if text.contains("airpods max") { return "airpodsmax" }
        if text.contains("airpods pro") { return "airpods.pro" }
        if text.contains("airpods") { return "airpods" }
        if text.contains("headphone") || text.contains("耳机") || kind == "bluetooth" { return "headphones" }
        return kind == "builtIn" ? (ARComputerIsPortable() ? "laptopcomputer" : "desktopcomputer") : "hifispeaker"
    }
}

/// SwiftUI tracks the route and the complete control snapshot independently.
/// A drag changes the latter without invalidating the player or the notch.
@MainActor
@Observable
final class AudioOutputStore {
    private(set) var state = AudioOutputState()
    private(set) var route = AudioOutputState().route

    func set(_ next: AudioOutputState) {
        guard next != state else { return }
        let nextRoute = next.route
        if nextRoute != route { route = nextRoute }
        state = next
    }
}

@MainActor
final class AudioOutputController {
    // Identity distinguishes two gestures that happen to end at the same volume.
    // The mute intent survives coalescing even after the UI shows the new level.
    private final class VolumeTarget {
        let uid: String
        let volume: Double
        let suppressionUntil: TimeInterval
        var needsUnmute: Bool

        init(uid: String, volume: Double, suppressionUntil: TimeInterval, needsUnmute: Bool) {
            self.uid = uid
            self.volume = volume
            self.suppressionUntil = suppressionUntil
            self.needsUnmute = needsUnmute
        }
    }

    unowned let model: AppModel
    private var timer: Timer?
    var pollInterval: TimeInterval? { timer?.timeInterval }
    private let events: AudioOutputEvents?
    private var enabled = false
    private var observingOutput = false
    private var playerVisible = false
    private var needsRebind = false
    private var queuedRefresh: Task<Void, Never>?
    private var visibilitySubscription: AnyCancellable?
    private var musicSubscription: AnyCancellable?
    private var lastAudible: [String: Double] = [:]
    private var pendingTask: AudioWriteTask?
    private var localTarget: VolumeTarget?
    private let volumeWriter: (String, Double) -> Bool
    private let muteWriter: (String, Bool) -> Bool
    private let scheduler: AudioWriteScheduling
    private let readOutput: () -> [AnyHashable: Any]
    init(_ model: AppModel,
         volumeWriter: ((String, Double) -> Bool)? = nil,
         muteWriter: ((String, Bool) -> Bool)? = nil,
         scheduler: AudioWriteScheduling? = nil,
         readOutput: (() -> [AnyHashable: Any])? = nil,
         events: AudioOutputEvents? = nil) {
        self.model = model
        // Both native writers query the current hardware before applying a
        // change. A fixture must opt into its own writers and listeners.
        let native = readOutput == nil
        self.volumeWriter = volumeWriter ?? { native && ARSetOutputVolume($0, $1) }
        self.muteWriter = muteWriter ?? { native && ARSetOutputMuted($0, $1) }
        self.scheduler = scheduler ?? DispatchAudioWriteScheduler()
        self.readOutput = readOutput ?? { ARAudioOutputSnapshot() }
        self.events = events ?? (native ? AudioOutputEvents() : nil)
    }
    func start() {
        guard musicSubscription == nil else { return }
        visibilitySubscription = model.$presentation.map(\.retainsExpandedContent)
            .combineLatest(model.lockScreen.$musicCardVisible)
            .map { $0 || $1 }.removeDuplicates()
            .sink { [weak self] visible in
                guard let self else { return }
                self.playerVisible = visible
                guard self.enabled else { return }
                self.schedulePoll()
                if visible { self.queueRefresh(.route) }
            }
        musicSubscription = model.settings.$nowPlayingEnabled.removeDuplicates().sink { [weak self] enabled in
            guard let self else { return }
            if enabled && !self.model.previewMode {
                self.enabled = true
                self.refresh()
            } else {
                self.stopPolling()
            }
        }
    }
    func stop() {
        musicSubscription = nil
        visibilitySubscription = nil
        stopPolling()
    }
    isolated deinit { stop() }

    private func stopPolling() {
        enabled = false
        events?.stop()
        observingOutput = false
        needsRebind = false
        queuedRefresh?.cancel()
        queuedRefresh = nil
        timer?.invalidate(); timer = nil
        cancelVolumeChange()
    }

    // Keep the original cadence while controls are on screen or a driver
    // cannot be observed. The idle poll repairs silently missed notifications.
    private func schedulePoll() {
        let interval: TimeInterval = observingOutput && !playerVisible ? 30 : 0.5
        guard interval != pollInterval else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            let id = ObjectIdentifier(timer)
            MainActor.assumeIsolated {
                guard let self, let timer = self.timer, ObjectIdentifier(timer) == id else { return }
                self.refresh()
            }
        }
        if interval > 1 { timer?.tolerance = 1 }
    }

    private func queueRefresh(_ change: AudioOutputEvents.Change) {
        guard enabled else { return }
        // The write transaction already schedules a verified read. Route and
        // topology changes still interrupt a drag, even if the name is equal.
        if change == .level, localTarget != nil { return }
        if change == .topology { needsRebind = true }
        guard queuedRefresh == nil else { return }
        queuedRefresh = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.queuedRefresh = nil
            self.refresh()
        }
    }

    private func cancelVolumeChange() {
        localTarget = nil
        pendingTask?.cancel(); pendingTask = nil
    }
    func refresh() {
        guard enabled, !model.previewMode else { return }
        queuedRefresh?.cancel()
        queuedRefresh = nil
        if needsRebind {
            events?.stop()
            needsRebind = false
        }
        var d = readOutput()
        if let events {
            switch events.bind(d, onChange: { [weak self] in self?.queueRefresh($0) }) {
            case .current:
                observingOutput = true
            case .unavailable:
                observingOutput = false
            case .installed:
                // Close the read-to-registration race before publishing. If
                // the route moved again, retry on the fast poll, never spin.
                d = readOutput()
                observingOutput = events.matches(d)
                if !observingOutput { events.stop() }
            }
        }
        schedulePoll()
        var state = AudioOutputState(uid: d["uid"] as? String ?? "", name: d["name"] as? String ?? "",
            modelUID: d["modelUID"] as? String ?? "", kind: d["kind"] as? String ?? "", port: d["port"] as? String ?? "",
            volume: (d["volume"] as? NSNumber)?.doubleValue ?? 0, muted: d["muted"] as? Bool ?? false,
            canMute: d["canMute"] as? Bool ?? false, canSetVolume: d["canSetVolume"] as? Bool ?? false)
        if let localTarget {
            if state.uid != localTarget.uid || !state.canSetVolume {
                cancelVolumeChange()
            } else if ProcessInfo.processInfo.systemUptime < localTarget.suppressionUntil {
                state.volume = localTarget.volume
                if localTarget.volume > 0 { state.muted = false }
            }
        }
        if localTarget == nil, state.volume > 0 { lastAudible[state.uid] = state.volume }
        if model.output != state {
            model.output = state
            if model.connection.outputName != state.name { model.connection.outputName = state.name }
        }
    }
    func stepVolume(_ action: VolumeKeyAction, fine: Bool) {
        guard model.output.canSetVolume else { return }
        let current = model.output.muted ? 0 : model.output.volume
        setVolume(VolumeStep.target(current: current, action: action, fine: fine), expectedUID: model.output.uid)
    }
    func setVolume(_ value: Double, expectedUID: String) {
        guard enabled else { return }
        guard value.isFinite, !expectedUID.isEmpty, model.output.uid == expectedUID,
              model.output.canSetVolume else { refresh(); return }
        let target = min(1, max(0, value))
        let speed = model.settings.volumePreferences.speed
        // 1.7.9 VolumeManager: coalesce writes and keep the local target while
        // the CoreAudio callback still reports the previous value. The selected
        // speed changes the actual write/refresh timing, not just the HUD.
        let needsUnmute = model.output.muted || (localTarget?.uid == expectedUID && localTarget?.needsUnmute == true)
        cancelVolumeChange()
        let change = VolumeTarget(uid: expectedUID, volume: target,
            suppressionUntil: ProcessInfo.processInfo.systemUptime + speed.callbackSuppression,
            needsUnmute: needsUnmute)
        localTarget = change
        var feedback = model.output
        feedback.volume = target
        if target > 0 { feedback.muted = false }
        model.output = feedback
        pendingTask = scheduler.schedule(after: speed.writeDelay) { [weak self] in
            guard let self, self.localTarget === change, self.model.output.uid == expectedUID else { return }
            let written = self.volumeWriter(expectedUID, target)
            if written, target > 0 {
                self.lastAudible[expectedUID] = target
                if change.needsUnmute, self.model.output.canMute, self.muteWriter(expectedUID, false) {
                    change.needsUnmute = false
                }
            }
            self.pendingTask = self.scheduler.schedule(after: speed.refreshDelay) { [weak self] in
                guard let self, self.localTarget === change else { return }
                self.pendingTask = nil
                self.localTarget = nil
                self.refresh()
            }
        }
    }
    func toggleMute() {
        guard enabled else { return }
        let output = model.output
        cancelVolumeChange()
        if output.effectivelyMuted {
            // A zero-volume slider can have its native mute bit unset. Restore
            // the last audible level as well as clearing mute in that case.
            if output.volume <= 0, output.canSetVolume {
                guard volumeWriter(output.uid, lastAudible[output.uid] ?? 0.25) else { refresh(); return }
            }
            if output.canMute { _ = muteWriter(output.uid, false) }
        } else if output.canMute { _ = muteWriter(output.uid, true) }
        else if output.canSetVolume { _ = volumeWriter(output.uid, 0) }
        refresh()
    }
}

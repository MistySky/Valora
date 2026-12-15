import AppKit
import Combine
import ReferenceCore

/// Narrow test seam for the real SystemMediaSource. Production always injects
/// the bundled source; tests can observe start/stop and simulate stream errors.
@MainActor
protocol MediaStreamProviding: AnyObject {
    func setFrameHandler(_ handler: MediaFrameHandler?)
    var onError: (@MainActor (String) -> Void)? { get set }
    func start()
    func stop()
    func perform(_ arguments: [String], expected: SystemMediaSnapshot, requireSameTrack: Bool,
                 completion: @escaping @MainActor (Bool) -> Void)
}

extension SystemMediaSource: MediaStreamProviding {}

/// Repeating timer seam so the 0.25s playback anchor can be observed without a
/// real run loop in tests.
@MainActor
protocol MediaTickToken: AnyObject {
    var isRunning: Bool { get }
    func cancel()
}

@MainActor
protocol MediaTickScheduling: AnyObject {
    func schedule(_ action: @escaping @MainActor () -> Void) -> any MediaTickToken
}

@MainActor
final class TimerMediaTickScheduler: MediaTickScheduling {
    static let interval: TimeInterval = 0.25

    private final class Token: MediaTickToken {
        private let timer: Timer
        init(_ timer: Timer) { self.timer = timer }
        var isRunning: Bool { timer.isValid }
        func cancel() { timer.invalidate() }
    }

    func schedule(_ action: @escaping @MainActor () -> Void) -> any MediaTickToken {
        let timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { action() }
        }
        return Token(timer)
    }
}

/// System-only media pipeline. The archived player-specific AppleScript / QQ
/// branches are intentionally not migrated: this round has one source, the
/// current macOS Now Playing session, read through the bundled adapter.
@MainActor
final class MediaController {
    unowned let model: AppModel
    private var tickToken: (any MediaTickToken)?
    private var tickGeneration: UInt64 = 0
    private let system: any MediaStreamProviding
    private var playback: PlaybackSession
    private var activeStreamID: UUID?
    private var isActive = false
    private var retryNotBefore: TimeInterval = 0
    private let retryInterval: TimeInterval
    private let tickScheduler: any MediaTickScheduling
    var refreshDisplayPower: (() -> Void)?
    private var allDisplaysAsleep = false
    private var subscriptions = Set<AnyCancellable>()
    private var tick = 0
    private var commandGeneration: UInt64 = 0

    init(_ model: AppModel,
         system: any MediaStreamProviding = SystemMediaSource(),
         retryInterval: TimeInterval = 1.0,
         tickScheduler: any MediaTickScheduling = TimerMediaTickScheduler(),
         seekConfirmationWindow: TimeInterval = 1.5) {
        self.model = model
        self.system = system
        self.retryInterval = max(0, retryInterval)
        self.tickScheduler = tickScheduler
        self.playback = PlaybackSession(confirmationWindow: seekConfirmationWindow)
    }

    func start() {
        guard !isActive else { return }      // repeated start must not stack timers
        isActive = true
        commandGeneration &+= 1
        model.settings.$nowPlayingEnabled.removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self] enabled in
            MainActor.assumeIsolated { self?.applyNowPlayingEnabled(enabled) }
        }.store(in: &subscriptions)
        // Expanding the player or revealing the lock card must show a fresh
        // anchor immediately instead of waiting for the next collapsed 1Hz
        // sample; the same holds when the surface goes away (the anchor is
        // republished so the low-frequency cadence starts from a known value).
        Publishers.Merge(
            model.$presentation.map(\.retainsExpandedContent)
                .combineLatest(model.$expandedShowsMonitor)
                .map { retained, monitor in retained && !monitor }
                .removeDuplicates().eraseToAnyPublisher(),
            model.lockScreen.$musicCardVisible.removeDuplicates().eraseToAnyPublisher()
        ).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.publishProgressNow() }
        }.store(in: &subscriptions)
        applyNowPlayingEnabled(model.settings.nowPlayingEnabled)
    }

    /// The adapter pushes changes independently of the presentation clock.
    /// An enabled, connected stream may have nothing to animate for hours.
    private func applyNowPlayingEnabled(_ enabled: Bool) {
        guard isActive else { return }
        if enabled {
            refresh()
        } else {
            invalidate()
            clearMedia()
        }
    }

    private func synchronizeClock() {
        guard isActive, !model.previewMode, model.settings.nowPlayingEnabled else {
            stopTick()
            return
        }
        // A local play/pause command can lead the source. Keep the existing
        // sampling policy until both agree to pause. A pending seek still
        // needs its deadline, and sleeping displays need the wake fallback.
        let advancing = playback.hasSource && (model.playing || playback.latest?.playing == true)
        guard advancing || playback.hasPendingSeek || allDisplaysAsleep || activeStreamID == nil else {
            stopTick()
            return
        }
        guard tickToken == nil else { return }
        tick = 0
        tickToken = tickScheduler.schedule { [weak self, generation = tickGeneration] in
            MainActor.assumeIsolated {
                guard let self, self.tickGeneration == generation, !self.model.previewMode else { return }
                self.updateProgressOnTick()
                // Wake or seek expiry may have retired this clock synchronously.
                guard self.tickGeneration == generation else { return }
                self.tick += 1
                if self.activeStreamID == nil, self.tick % 4 == 0 { self.refresh() }
            }
        }
    }

    func setAllDisplaysAsleep(_ asleep: Bool) {
        guard asleep != allDisplaysAsleep else { return }
        allDisplaysAsleep = asleep
        if !asleep { publishProgressNow() }
        synchronizeClock()
    }

    private func updateProgressOnTick() {
        // Display notifications can be missed on the lock screen. Reuse the
        // existing playback tick to confirm power once a second while playing,
        // and on each tick until a sleeping display comes back.
        let wasAsleep = allDisplaysAsleep
        if wasAsleep || (playback.hasSource && model.playing && tick % 4 == 0) {
            refreshDisplayPower?()
        }
        if allDisplaysAsleep {
            // A seek confirmation deadline still applies while the UI is dark.
            if playback.hasPendingSeek { expirePendingSeekIfNeeded(at: Date()) }
            return
        }
        // A wake discovered by this tick already published the current anchor.
        guard !wasAsleep, playback.hasSource else { return }
        if !model.playing {
            publishProgressNow(onlyIfChanged: true)
        } else if progressSurfaceVisible || tick % 4 == 0 {
            // 4 Hz for visible progress bars, 1 Hz for collapsed lyric anchors.
            publishProgressNow()
        }
    }

    /// Anything that actually draws `MediaProgressView`: the expanded player
    /// (still mounted while expanding/collapsing) or the lock music card. The
    /// compact strip has no elapsed-dependent content.
    private var progressSurfaceVisible: Bool {
        (model.presentation.retainsExpandedContent && !model.expandedShowsMonitor) || model.lockScreen.musicCardVisible
    }

    private func publishProgressNow(onlyIfChanged: Bool = false) {
        guard !allDisplaysAsleep, playback.hasSource, !model.previewMode else { return }
        let now = Date()
        expirePendingSeekIfNeeded(at: now)
        if let sample = playback.sample(at: now, rate: model.playing ? model.playbackRate : 0,
                                        duration: model.duration, ifChangedFrom: onlyIfChanged ? model.elapsed : nil) {
            model.progress.set(sample)
        }
    }

    private func expirePendingSeekIfNeeded(at date: Date) {
        guard playback.hasPendingSeek,
              let restored = playback.expireSeek(at: date, uptime: ProcessInfo.processInfo.systemUptime) else { return }
        model.progress.set(restored)
        synchronizeClock()
    }

    private func stopTick() {
        guard let tickToken else { return }
        tickGeneration &+= 1
        self.tickToken = nil
        tickToken.cancel()
    }

    func stop() {
        guard isActive else { return }   // repeated stop must not touch another cycle
        isActive = false
        commandGeneration &+= 1
        invalidate()
        // A restarted controller registers a fresh preference subscription; the
        // old one must be cancelled here or every cycle would process the same
        // change again (one disable → two source stops, growing per restart).
        subscriptions.removeAll()
        system.setFrameHandler(nil)
        system.onError = nil
    }

    isolated deinit {
        // The unowned model may itself be tearing down. Only release resources
        // still owned by this session, without calling stop() or invalidate().
        if isActive {
            tickToken?.cancel()
            system.setFrameHandler(nil)
            system.onError = nil
            if activeStreamID != nil { system.stop() }
        }
    }

    func invalidate() {
        commandGeneration &+= 1
        stopTick()
        // Retire both command and source callbacks before stop() can call back.
        activeStreamID = nil
        playback.reset()
        model.presenter.cancelPeek(reset: true)
        system.stop()
        retryNotBefore = 0
    }

    func refresh() {
        guard isActive, !model.previewMode, model.settings.nowPlayingEnabled else { return }
        // "System" always means the real macOS Now Playing session. There is no
        // player-selection branch in this candidate.
        guard activeStreamID == nil else { return }
        guard ProcessInfo.processInfo.systemUptime >= retryNotBefore else { return }
        // A reconnect replaces the source callbacks while the playback tick
        // continues. A queued event from an earlier stream must stay retired.
        let streamID = UUID()
        activeStreamID = streamID
        system.setFrameHandler { [weak self] frame in
            guard let self, self.activeStreamID == streamID else { return }
            self.applySystem(frame)
            self.synchronizeClock()
        }
        system.onError = { [weak self] error in
            guard let self, self.activeStreamID == streamID else { return }
            self.activeStreamID = nil
            self.retryNotBefore = ProcessInfo.processInfo.systemUptime + self.retryInterval
            self.clearMedia(error: error)
            self.synchronizeClock()
        }
        system.start()
        // A reconnected source may stay silent until the next song starts.
        synchronizeClock()
    }

    private func clearMedia(error: String? = nil) {
        commandGeneration &+= 1
        playback.reset()
        model.presenter.mediaSessionWillEnd()
        // Empty reports can repeat. Retire commands and refresh the time
        // anchor on each one, but only publish fields that actually changed.
        if model.title != "暂无播放" { model.title = "暂无播放" }
        if !model.artist.isEmpty { model.artist = "" }
        if !model.album.isEmpty { model.album = "" }
        model.artwork = nil
        if model.duration != 0 { model.duration = 0 }
        model.setElapsed(0, sampledAt: Date())
        if model.playing { model.playing = false }
        if model.playbackRate != 1 { model.playbackRate = 1 }
        model.playbackSource.clear(error: error)
        model.lyricsController?.mediaMetadataChanged()
        model.presenter.mediaStateChanged()
    }

    private func applySystem(_ frame: MediaFrame?) {
        guard !model.previewMode else { return }
        guard let frame else { clearMedia(); return }
        let snapshot = frame.snapshot
        let old = playback.latest
        let changed = snapshot.identity != old?.identity
        let authoritativeStateChanged = changed || snapshot.playing != old?.playing
            || snapshot.rate != old?.rate || snapshot.duration != old?.duration
        if authoritativeStateChanged {
            // Any new source-authoritative state invalidates a previous
            // pending command completion, even on the same track.
            commandGeneration &+= 1
        }
        // A report without a source timestamp must not start its clock after
        // decoding. Pending seeks still expire and confirm at delivery time.
        let anchor = playback.hasPendingSeek ? Date() : frame.receivedAt
        expirePendingSeekIfNeeded(at: anchor)
        let sample = playback.receive(snapshot, at: anchor)
        model.applyArtwork(from: frame, trackChanged: changed)
        // A full source event often only updates the playback anchor. Avoid
        // republishing unchanged metadata to every view/window coordinator.
        // Compare the live model (not the previous snapshot), so authoritative
        // state still corrects optimistic play/pause feedback immediately.
        if model.title != snapshot.title { model.title = snapshot.title }
        if model.artist != snapshot.artist { model.artist = snapshot.artist }
        if model.album != snapshot.album { model.album = snapshot.album }
        if model.playing != snapshot.playing { model.playing = snapshot.playing }
        if model.playbackRate != snapshot.rate { model.playbackRate = snapshot.rate }
        if model.duration != snapshot.duration { model.duration = snapshot.duration }
        if let sample { model.progress.set(sample) }
        model.playbackSource.apply(snapshot)
        model.lyricsController?.mediaMetadataChanged()
        updateSongPeek()
    }

    private func updateSongPeek() {
        model.presenter.mediaStateChanged()
        let identity = model.hasTrack ? [model.playbackSource.name, model.playbackSource.bundleIdentifier, model.title, model.artist, model.album].joined(separator: "\u{0}") : nil
        if let receiver = model.trackChangeReceiver {
            receiver.handleTrackChanged(identity)
        } else {
            model.presenter.trackChanged(identity: identity)
        }
    }

    func command(_ command: MediaCommand) {
        if model.previewMode {
            if command == .playPause { model.playing.toggle() }
            return
        }
        guard model.hasTrack, model.playbackSource.canControl,
              command == .playPause || model.playbackSource.canSkip else { return }
        guard let snapshot = playback.latest else { return }
        commandGeneration &+= 1
        let generation = commandGeneration
        let previousPlaying = model.playing
        // Give the button immediate, reversible feedback; the real system
        // command still runs on the bounded command queue and a failure
        // restores the actual state.
        if command == .playPause {
            model.playing.toggle()
            synchronizeClock()
        }
        system.perform(["send", String(command.rawValue)], expected: snapshot, requireSameTrack: false) { [weak self] ok in
            guard let self, generation == self.commandGeneration else { return }
            if !ok {
                if command == .playPause {
                    self.model.playing = previousPlaying
                    self.synchronizeClock()
                }
                self.model.playbackSource.error = "播放来源已改变或未接受控制，请重试。"
            }
        }
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite, model.previewMode || model.playbackSource.canSeek else { return }
        let target = MediaProgressState.clamp(seconds, duration: model.duration)
        if model.previewMode { model.elapsed = target; return }
        guard let micros = Self.seekMicros(target),
              let seek = playback.beginSeek(to: target, at: Date(),
                                            uptime: ProcessInfo.processInfo.systemUptime) else { return }
        model.progress.set(seek.sample)
        model.playbackSource.error = nil
        synchronizeClock()
        system.perform(["seek", String(micros)], expected: seek.source, requireSameTrack: true) { [weak self, id = seek.id] ok in
            guard !ok, let self, let restored = self.playback.failSeek(id, at: Date()) else { return }
            self.model.progress.set(restored)
            self.synchronizeClock()
            self.model.playbackSource.error = "当前歌曲已改变或未接受进度调整，请重试。"
        }
    }

    /// Convert clamped seconds to the adapter's microsecond parameter without
    /// trapping on finite-but-unrepresentable input. Truncation matches the
    /// archived `Int64(target * 1_000_000)` for all values that fit.
    static func seekMicros(_ seconds: Double) -> Int64? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let scaled = seconds * 1_000_000
        guard scaled.isFinite, scaled >= 0,
              scaled < 9_223_372_036_854_775_808.0 else { return nil }
        return Int64(scaled)
    }
}

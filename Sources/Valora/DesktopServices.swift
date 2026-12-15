import AppKit
import Combine

@MainActor
protocol DesktopLockService: AnyObject {
    func setEnabled(_ enabled: Bool)
    func stop()
}

extension LockMusicCoordinator: DesktopLockService {}

/// Bind a complete set before mounting any interactive views. The set is
/// immutable so teardown always addresses the controllers that were started.
@MainActor
struct DesktopControllers {
    let model: AppModel
    let media: MediaController
    let audio: AudioOutputController
    let bluetooth: ConnectivityController

    init(model: AppModel, media: MediaController, audio: AudioOutputController,
         bluetooth: ConnectivityController) {
        self.model = model
        self.media = media
        self.audio = audio
        self.bluetooth = bluetooth
        model.media = media
        model.audio = audio
        model.bluetooth = bluetooth
    }
}

/// One production session owns its observers and services. Preview and
/// verification launches never create this owner.
@MainActor
final class DesktopServices {
    private let controllers: DesktopControllers
    private var model: AppModel { controllers.model }
    private let lyrics: LyricsController?
    private let lockMusic: any DesktopLockService
    private let power: DisplayPowerMonitor
    private let systemLocked: AnyPublisher<Bool, Never>
    private let makeProvider: @MainActor () -> CodexUsageProvider
    private let setWaveformAsleep: @MainActor (Bool) -> Void
    private var subscriptions = Set<AnyCancellable>()
    private enum Phase { case ready, running, stopped }
    private var phase = Phase.ready

    init(controllers: DesktopControllers, lockMusic: any DesktopLockService,
         power: DisplayPowerMonitor = DisplayPowerMonitor(),
         systemLocked: AnyPublisher<Bool, Never> = lockEvents(),
         makeProvider: @escaping @MainActor () -> CodexUsageProvider = makeCodexUsageProvider,
         setWaveformAsleep: @escaping @MainActor (Bool) -> Void = CompactWaveformView.setDisplaysAsleep) {
        self.controllers = controllers
        self.lyrics = controllers.model.lyricsController
        self.lockMusic = lockMusic
        self.power = power
        self.systemLocked = systemLocked
        self.makeProvider = makeProvider
        self.setWaveformAsleep = setWaveformAsleep
    }

    func start() {
        // A retired owner must not reclaim a newer session's controllers.
        guard phase == .ready else { return }
        phase = .running
        lockMusic.setEnabled(model.settings.lockPreferences.enabled)
        model.settings.$lockPreferences.map(\.enabled).removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in self?.lockMusic.setEnabled(enabled) }
            .store(in: &subscriptions)

        // Obtain one authoritative reading before any quota demand or media
        // tick. A new session may inherit a sleeping process-wide waveform.
        power.followSettings(model.settings).store(in: &subscriptions)
        power.onChange = { [weak media = controllers.media, lyricsPower = model.lyricsDisplayPower,
                            setWaveformAsleep] asleep in
            // Publish the fresh playback anchor before resuming any rendering.
            media?.setAllDisplaysAsleep(asleep)
            lyricsPower.setAsleep(asleep)
            setWaveformAsleep(asleep)
        }
        power.onChange?(power.allDisplaysAsleep)
        controllers.media.refreshDisplayPower = { [weak power] in power?.refresh() }
        CodexNotchDemand.observe(model, systemLocked: systemLocked,
            displaysAsleep: power.activeReadings, makeProvider: makeProvider)
            .store(in: &subscriptions)

        controllers.media.start()
        controllers.audio.start()
        controllers.bluetooth.start()
    }

    func stop() {
        guard phase == .running else { return }
        phase = .stopped
        // Detach demand before releasing displays or returning the lock panel
        // to the desktop. Those operations can synchronously publish changes.
        subscriptions.removeAll()
        controllers.media.refreshDisplayPower = nil
        power.onChange = nil
        power.stop()
        model.codexUsage?.stop()
        lockMusic.stop()
        lyrics?.cancel()
        controllers.media.stop()
        controllers.audio.stop()
        controllers.bluetooth.stop()
    }

    isolated deinit { stop() }

    private static func lockEvents() -> AnyPublisher<Bool, Never> {
        Deferred {
            let center = DistributedNotificationCenter.default()
            let lock = center.publisher(for: Notification.Name("com.apple.screenIsLocked")).map { _ in true }
            let unlock = center.publisher(for: Notification.Name("com.apple.screenIsUnlocked")).map { _ in false }
            return lock.merge(with: unlock)
                .receive(on: DispatchQueue.main)
                .prepend(LockActivationRegistry.productionSessionLocked() ?? false)
        }.eraseToAnyPublisher()
    }

    private static func makeCodexUsageProvider() -> CodexUsageProvider {
        let client = CodexAppServerClient.locate().map { CodexAppServerClient(executable: $0) }
        return CodexUsageProvider(readLimits: {
            guard let client else { throw CodexUsageError.missingEngine }
            return try await client.readRateLimits()
        })
    }
}

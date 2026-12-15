import Combine
import Foundation
import ReferenceCore
import Synchronization

extension AppModel {
    /// Capture the exact matching duration and its rounded track identity
    /// together, even before the provider has published a lyric result.
    var lyricsRequest: LyricsRequest {
        LyricsRequest(title: title, artist: artist, album: album, duration: duration)
    }
}

private extension Publisher where Output: Equatable, Failure == Never {
    /// Seed deduplication with the current value. The controller reads that
    /// value synchronously when it installs either subscription.
    func lyricChanges() -> AnyPublisher<Void, Never> {
        removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
    }
}

/// Compare only inputs used by the two lyric surfaces, before scheduling
/// main-queue work. A change to either surface still reads the committed model.
@MainActor
enum LyricsDemand {
    private struct Options: Equatable {
        let desktop: Bool
        let lockScreen: Bool
    }

    static func surfaceChanges(in model: AppModel) -> Publishers.MergeMany<AnyPublisher<Void, Never>> {
        Publishers.MergeMany(
            model.settings.$musicPreferences.map {
                Options(desktop: $0.showLyrics, lockScreen: $0.showsLockScreenLyrics)
            }.lyricChanges(),
            model.settings.$nowPlayingEnabled.lyricChanges(),
            model.settings.$lockPreferences.map(\.enabled).lyricChanges(),
            model.settings.$showNotch.lyricChanges(),
            model.$screenHidden.lyricChanges(),
            model.$notchSurfaceOnScreen.lyricChanges(),
            model.lockScreen.$musicCardVisible.lyricChanges(),
            model.lockScreen.$isSessionLocked.lyricChanges(),
            model.lockScreen.$indicator.map(\.isLocking).lyricChanges()
        )
    }

    static func metadataChanges(in model: AppModel) -> Publishers.MergeMany<AnyPublisher<Void, Never>> {
        Publishers.MergeMany(
            model.$title.lyricChanges(),
            model.$artist.lyricChanges(),
            model.$album.lyricChanges(),
            model.$duration.lyricChanges(),
            model.$mediaIdle.map(\.visible).lyricChanges(),
            model.sourceVisibilityChanges
        )
    }
}

/// Owns the lyrics request lifecycle. Network work lives in `LyricsProviding`;
/// this controller only compares metadata identities, cancels stale work and
/// publishes UI state. No timer or elapsed-tick search exists.
@MainActor
final class LyricsController {
    unowned let model: AppModel
    private let makeProvider: @MainActor () -> any LyricsProviding
    private var activeProvider: (any LyricsProviding)?
    private let budget: TimeInterval
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var currentIdentity: LyricsTrackIdentity?
    /// Identity whose in-flight load was cancelled because the surface went
    /// away (not because it failed). Only this case may resume when the same
    /// surface comes back; failures and timeouts never auto-retry.
    private var interruptedIdentity: LyricsTrackIdentity?
    private var started = false
    private var demandSubscription: AnyCancellable?
    private var metadataSubscription: AnyCancellable?

    convenience init(model: AppModel, provider: any LyricsProviding, budget: TimeInterval = 3) {
        self.init(model: model, makeProvider: { provider }, budget: budget)
    }

    init(model: AppModel, makeProvider: @escaping @MainActor () -> any LyricsProviding,
         budget: TimeInterval = 3) {
        self.model = model
        self.makeProvider = makeProvider
        self.budget = max(0, budget)
    }

    func start() {
        guard !started else { return }
        started = true
        demandSubscription = LyricsDemand.surfaceChanges(in: model)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.reconcileDemand() }
        reconcileDemand()
    }

    private func reconcileDemand() {
        guard started else { return }
        if model.settings.nowPlayingEnabled && (desktopCanShowLyrics || lockNeedsLyrics) {
            if metadataSubscription == nil {
                metadataSubscription = LyricsDemand.metadataChanges(in: model)
                    .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.mediaMetadataChanged() }
            }
        } else {
            metadataSubscription = nil
        }
        update()
    }

    /// Called synchronously after the media controller has written a complete
    /// metadata snapshot, so old lyrics do not survive a track change frame.
    func mediaMetadataChanged() {
        // A hidden surface unsubscribes, but a complete media snapshot can
        // still invalidate a retained timeline before the card reappears.
        guard started, metadataSubscription != nil || currentIdentity != nil else { return }
        update()
    }

    /// Isolated QA seam: reports whether this controller still owns a running
    /// request. It does not expose or retain the task itself.
    var verificationTaskIsActive: Bool { task != nil }

    /// Any surface that actually shows lyrics: the notch player, or the real lock
    /// music card. The lock card must not depend on the desktop surface, display
    /// selection, simulated-notch settings or the notch being on screen.
    private var desktopCanShowLyrics: Bool {
        model.settings.musicPreferences.showLyrics && model.settings.showNotch && !model.screenHidden
            && model.notchSurfaceOnScreen && (!model.lockScreen.isSessionLocked || model.isLockTransitioning)
    }

    private var lockNeedsLyrics: Bool {
        model.settings.lockPreferences.enabled && model.settings.musicPreferences.showsLockScreenLyrics
            && model.lockScreen.musicCardVisible
    }

    private var surfaceNeedsLyrics: Bool {
        model.settings.nowPlayingEnabled && ((desktopCanShowLyrics && model.showsMusicActivity) || lockNeedsLyrics)
    }

    func cancel() {
        started = false
        demandSubscription = nil
        metadataSubscription = nil
        clearLyrics()
        activeProvider = nil
    }

    private func clearLyrics() {
        cancelCurrentTask()
        generation &+= 1
        currentIdentity = nil
        interruptedIdentity = nil
        if model.lyrics != LyricsDisplayState() { model.lyrics = LyricsDisplayState() }
    }

    private func update() {
        let preferences = model.settings.musicPreferences
        let enabled = model.settings.nowPlayingEnabled && (preferences.showLyrics ||
            (preferences.lockScreenLyrics && model.settings.lockPreferences.enabled))
        guard enabled, model.hasTrack else {
            clearLyrics()
            // Preserve a warm cache through a source gap or lock handoff.
            // Only a disabled feature or a retired session drops its owner.
            if !enabled { activeProvider = nil }
            return
        }
        let request = model.lyricsRequest
        let identity = request.identity
        // No surface showing lyrics: never start a request, and cancel any
        // in-flight one. A loaded timeline is retained (the surface may come
        // back with the same track).
        guard surfaceNeedsLyrics else {
            if let currentIdentity, currentIdentity != identity {
                clearLyrics()
            } else if task != nil || model.lyrics.status == .loading {
                cancelCurrentTask()
                generation &+= 1
                if model.lyrics.status == .loading {
                    model.lyrics = LyricsDisplayState(status: .unavailable, identity: currentIdentity)
                    interruptedIdentity = currentIdentity
                }
            }
            return
        }
        if identity == currentIdentity, interruptedIdentity != identity { return }
        cancelCurrentTask()
        interruptedIdentity = nil
        generation &+= 1
        currentIdentity = identity

        let token = generation
        model.lyrics = LyricsDisplayState(status: .loading, identity: identity)
        let provider = activeProvider ?? makeProvider()
        activeProvider = provider
        task = Task { @MainActor [weak self, provider, budget] in
            guard self != nil, !Task.isCancelled else { return }
            defer {
                if let self, self.generation == token { self.task = nil }
            }
            do {
                // A provider may outlive the deadline or ignore cancellation.
                // Its task needs only the request and the provider.
                let providerTask = Task {
                    try Task.checkCancellation()
                    return try await provider.lyrics(for: request)
                }
                let result = try await LyricsDeadlineRace.resolve(providerTask, within: budget)
                guard let self, !Task.isCancelled, self.generation == token,
                      self.currentIdentity == identity,
                      self.surfaceNeedsLyrics else { return }
                switch result {
                case .timed(let timeline), .wordTimed(let timeline):
                    self.model.lyrics = LyricsDisplayState(status: .ready, timeline: timeline,
                                                           identity: identity)
                case .noLyrics:
                    self.model.lyrics = LyricsDisplayState(status: .noLyrics, identity: identity)
                case .instrumental:
                    self.model.lyrics = LyricsDisplayState(status: .instrumental, identity: identity)
                case .unsynchronized:
                    self.model.lyrics = LyricsDisplayState(status: .unsynchronized, identity: identity)
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.generation == token,
                      self.currentIdentity == identity,
                      self.surfaceNeedsLyrics else { return }
                self.model.lyrics = LyricsDisplayState(status: .unavailable, identity: identity)
            }
        }
    }

    private func cancelCurrentTask() {
        task?.cancel()
        task = nil
    }

    isolated deinit {
        task?.cancel()
    }
}

/// Races provider completion against the deadline without a structured task
/// group. A task group waits for every child on scope exit, so a provider that
/// ignores cancellation would keep the controller's 3s deadline stuck. This
/// gate resumes the controller as soon as either side wins, cancels both
/// underlying tasks, and ignores late provider completion.
final class LyricsDeadlineRace<Value: Sendable>: Sendable {
    private enum Phase {
        case initial
        case waiting(CheckedContinuation<Value, Error>)
        case pending(Result<Value, Error>)
        case finished
    }
    private let phase = Mutex(Phase.initial)
    private let provider: Task<Value, Error>
    private let timeout: Task<Value, Error>

    static func resolve(_ provider: Task<Value, Error>, within budget: TimeInterval) async throws -> Value {
        let timeout = Task<Value, Error> {
            try await Task.sleep(for: .seconds(budget))
            throw LyricsFetchError.timedOut
        }
        let race = LyricsDeadlineRace(provider: provider, timeout: timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { race.attach($0) }
        } onCancel: {
            race.cancel()
        }
    }

    private init(provider: Task<Value, Error>, timeout: Task<Value, Error>) {
        self.provider = provider
        self.timeout = timeout
    }

    private func attach(_ continuation: CheckedContinuation<Value, Error>) {
        let pending = phase.withLock { state -> Result<Value, Error>? in
            switch state {
            case .initial:
                state = .waiting(continuation)
                return nil
            case .pending(let result):
                state = .finished
                return result
            case .waiting, .finished:
                preconditionFailure("A deadline race can only be awaited once")
            }
        }
        if let pending { continuation.resume(with: pending) }
        else { startWaiters() }
    }

    private func cancel() {
        finish(.failure(CancellationError()))
    }

    private func startWaiters() {
        Task { [weak self] in
            guard let self else { return }
            do { self.finish(.success(try await self.provider.value)) }
            catch { self.finish(.failure(error)) }
        }
        Task { [weak self] in
            guard let self else { return }
            do { self.finish(.success(try await self.timeout.value)) }
            catch { self.finish(.failure(error)) }
        }
    }

    private func finish(_ result: Result<Value, Error>) {
        // Cancellation can arrive before the continuation is installed.
        // Neither task cancellation nor resumption may run inside the lock.
        let (won, continuation) = phase.withLock { state -> (Bool, CheckedContinuation<Value, Error>?) in
            switch state {
            case .initial:
                state = .pending(result)
                return (true, nil)
            case .waiting(let continuation):
                state = .finished
                return (true, continuation)
            case .pending, .finished:
                return (false, nil)
            }
        }
        guard won else { return }
        if case .failure = result { provider.cancel() }
        timeout.cancel()
        continuation?.resume(with: result)
    }
}

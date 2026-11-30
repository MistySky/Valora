import Combine
import Foundation
import Observation

enum CodexNotchDemand: Equatable {
    case disabled, suspended, compact, expanded

    /// Subscribe to system lock events only while quota is enabled. The lock
    /// card can be disabled independently, so its presentation flag alone
    /// cannot tell whether the desktop is available.
    @MainActor
    static func observe(_ model: AppModel, systemLocked: AnyPublisher<Bool, Never>,
                        displaysAsleep: AnyPublisher<Bool, Never>,
                        makeProvider: @escaping @MainActor () -> CodexUsageProvider) -> AnyCancellable {
        let desktopAvailable = model.$notchSurfaceOnScreen
            .combineLatest(model.$isSessionLocked, systemLocked, displaysAsleep)
            .map { visible, lockPresentation, locked, asleep in
                visible && !lockPresentation && !locked && !asleep
            }
            .removeDuplicates()
        let enabledDemand = desktopAvailable.combineLatest(model.$presentation.map(\.expanded).removeDuplicates(),
                                                           model.$notchGeometry.map(\.hasPhysicalNotch).removeDuplicates())
            .map { available, expanded, physical -> Self in
                guard available else { return .suspended }
                if expanded { return .expanded }
                return physical ? .suspended : .compact
            }
            .eraseToAnyPublisher()
        return model.settings.$codexUsageEnabled.removeDuplicates()
            .map { $0 ? enabledDemand : Just(Self.disabled).eraseToAnyPublisher() }
            .switchToLatest()
            .removeDuplicates()
            .sink { [weak model] demand in
                guard let model else { return }
                switch demand {
                case .disabled: model.codexUsage?.stop()
                case .suspended: model.codexUsage?.suspend()
                case .compact, .expanded:
                    let provider = model.codexUsage ?? makeProvider()
                    if model.codexUsage == nil { model.codexUsage = provider }
                    provider.start()
                    if demand == .expanded { provider.refreshOnOpen() }
                }
            }
    }
}

/// Owns one bounded Codex quota read at a time. It never sends a model request,
/// changes a login, reads auth.json, starts a thread/turn, or consumes a reset
/// credit. The only transport allowed is the app-server allowlist in
/// `CodexAppServerClient`.
@MainActor
@Observable
final class CodexUsageProvider {
    private(set) var snapshot: CodexUsageSnapshot = .initial
    private(set) var isRefreshing = false
    #if VALORA_DEVELOPMENT
    var isRunningForTest: Bool { active }
    #endif

    @ObservationIgnored private let readLimits: @Sendable () async throws -> CodexRateLimits
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored let refreshInterval: TimeInterval
    @ObservationIgnored let freshnessInterval: TimeInterval
    @ObservationIgnored let failureCooldown: TimeInterval
    @ObservationIgnored private var active = false
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    @ObservationIgnored private var scheduledRefresh: (any CodexScheduledRefresh)?
    @ObservationIgnored private let scheduler: any CodexRefreshScheduling
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var lastFailureAt: Date?
    @ObservationIgnored private var suspendedSnapshot: CodexUsageSnapshot?
    @ObservationIgnored private(set) var requestCount = 0
    @ObservationIgnored private(set) var completionCount = 0
    @ObservationIgnored private(set) var discardedCount = 0
    @ObservationIgnored private(set) var coalescedOpenCount = 0

    init(readLimits: @escaping @Sendable () async throws -> CodexRateLimits,
         now: @escaping @Sendable () -> Date = Date.init,
         refreshInterval: TimeInterval = 180,
         freshnessInterval: TimeInterval = 45,
         failureCooldown: TimeInterval = 60,
         scheduler: any CodexRefreshScheduling = CodexTimerRefreshScheduler()) {
        self.readLimits = readLimits
        self.now = now
        self.refreshInterval = max(30, refreshInterval)
        self.freshnessInterval = max(1, freshnessInterval)
        self.failureCooldown = max(1, failureCooldown)
        self.scheduler = scheduler
    }

    func start() {
        guard !active else { return }
        active = true
        if let saved = suspendedSnapshot {
            suspendedSnapshot = nil
            let current = now()
            if let observed = saved.observedAt, saved.hasSuccessfulData {
                let age = current.timeIntervalSince(observed)
                let crossedBoundary = Self.serviceBoundaries(saved).contains { observed < $0 && $0 <= current }
                if age >= 0, age < refreshInterval, !crossedBoundary {
                    snapshot = saved
                    if let failed = lastFailureAt {
                        let remaining = failureCooldown - current.timeIntervalSince(failed)
                        if remaining > 0, remaining <= failureCooldown {
                            scheduleNext(after: min(remaining, refreshInterval - age))
                            return
                        }
                    }
                    if age < freshnessInterval {
                        let interval = saved.hasMonitorDetail ? refreshInterval : freshnessInterval
                        scheduleNext(after: interval - age)
                        return
                    }
                }
            } else if let failed = lastFailureAt {
                let age = current.timeIntervalSince(failed)
                if age >= 0, age < failureCooldown {
                    snapshot = saved
                    scheduleNext(after: failureCooldown - age)
                    return
                }
            }
        }
        requestRefresh()
    }

    /// No visible destination currently needs a read. Only an in-memory
    /// result survives. start() checks its age and service dates before use.
    func suspend() {
        guard active else { return }
        if snapshot.status != .loading {
            suspendedSnapshot = snapshot
        }
        active = false
        generation &+= 1
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        // Do NOT clear inFlight/isRefreshing: a non-cooperative provider or
        // app-server child may still be alive. The completion path clears the
        // latch after the old work actually ends.
        inFlight?.cancel()
        pendingRefresh = false
        snapshot = .initial
    }

    /// The master switch and application teardown also forget the previous result.
    func stop() {
        suspend()
        suspendedSnapshot = nil
        consecutiveFailures = 0
        lastFailureAt = nil
    }

    /// Opening the notch reuses a fresh snapshot; it does not start a new
    /// app-server process. A stale snapshot may request one coalesced refresh.
    func refreshOnOpen() {
        guard active else { return }
        let current = now()
        if snapshot.hasSuccessfulData {
            // A cached snapshot is displayed during any refresh; only a
            // genuinely stale cache may trigger a read. A failed background
            // read must still honor its cooldown even though the snapshot
            // remains ready with old values.
            if let observed = snapshot.observedAt,
               current.timeIntervalSince(observed) < freshnessInterval {
                return
            }
            if let failed = lastFailureAt,
               current.timeIntervalSince(failed) < failureCooldown {
                return
            }
        } else if snapshot.status != .loading {
            if let failed = lastFailureAt,
               current.timeIntervalSince(failed) < failureCooldown {
                return
            }
        }
        // A click while a valid read is already in flight is covered by that
        // read; do not queue a redundant pending pass.
        guard inFlight == nil else { return }
        requestRefresh()
    }

    private func requestRefresh() {
        guard active else { return }
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        if inFlight != nil {
            pendingRefresh = true
            return
        }
        startRequest()
    }

    private func startRequest() {
        guard active, inFlight == nil else { return }
        isRefreshing = true
        // A background refresh keeps the last successful snapshot visible.
        // Only the first read, with no successful cache, may show loading.
        if !snapshot.hasSuccessfulData {
            snapshot = .loading()
        }
        requestCount &+= 1
        generation &+= 1
        let requestGeneration = generation
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let result: Result<CodexRateLimits, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await self.readLimits())
            } catch {
                result = .failure(error)
            }
            self.finishRequest(requestGeneration, result: result)
        }
        inFlight = task
    }

    private func finishRequest(_ requestGeneration: UInt64, result: Result<CodexRateLimits, Error>) {
        // Always release the actual ownership latch, even when this result is
        // stale or the provider was stopped/restarted. The generation only
        // decides whether it may commit.
        inFlight = nil
        isRefreshing = false
        completionCount &+= 1
        if active, requestGeneration == generation {
            switch result {
            case .success(let reading):
                consecutiveFailures = 0
                lastFailureAt = nil
                snapshot = CodexUsageSnapshot(reading: reading, now: now())
            case .failure(let error):
                consecutiveFailures += 1
                lastFailureAt = now()
                let failure = Self.failureSnapshot(error)
                // A transport timeout can retain its known snapshot during
                // an active session. A rejected or unauthenticated read cannot
                // establish that it still describes the same account.
                if snapshot.hasSuccessfulData, failure.status == .timedOut {
                    var stale = snapshot
                    stale.refreshErrorMessage = failure.message
                    snapshot = stale
                } else {
                    snapshot = failure
                }
            }
        } else {
            discardedCount &+= 1
        }
        guard active else { return }
        if pendingRefresh {
            pendingRefresh = false
            startRequest()
            return
        }
        if scheduledRefresh == nil { scheduleNext() }
    }

    private static func serviceBoundaries(_ snapshot: CodexUsageSnapshot) -> [Date] {
        [snapshot.fiveHour?.resetsAt, snapshot.week?.resetsAt].compactMap { $0 }
            + snapshot.resetCredits.compactMap(\.expiresAt)
    }

    private func scheduleNext(after interval: TimeInterval? = nil) {
        scheduledRefresh?.cancel()
        let base = refreshInterval
        let backoff = min(900, base * pow(2, Double(min(consecutiveFailures, 3))))
        // A reset is a real service event, not a local percentage. If it is
        // sooner than the normal 180s cadence, refresh at that boundary; the
        // service response remains the only source of the new value.
        let current = now()
        let resetBoundaries = Self.serviceBoundaries(snapshot)
            .map { $0.timeIntervalSince(current) }
            .filter { $0 > 0 }
        let nextRefresh = interval ?? backoff
        let delay = resetBoundaries.min().map { min(nextRefresh, $0) } ?? nextRefresh
        let token = generation
        scheduledRefresh = scheduler.schedule(after: max(1, delay)) { [weak self] in
            guard let self, self.generation == token else { return }
            self.requestRefresh()
        }
    }

    private static func failureSnapshot(_ error: Error) -> CodexUsageSnapshot {
        if let error = error as? CodexUsageError {
            switch error {
            case .missingEngine: return .failure(.missingEngine)
            case .notSignedIn, .processExited: return .failure(.notSignedIn)
            case .timeout: return .failure(.timedOut)
            case .protocolError(let message): return .failure(.protocolError, message: message)
            case .outputLimit: return .failure(.protocolError, message: "Codex 输出超过上限")
            }
        }
        return .failure(.unavailable, message: error.localizedDescription)
    }
}

extension CodexUsageSnapshot {
    init(reading: CodexRateLimits, now: Date) {
        self.init(status: .ready,
                  fiveHour: reading.fiveHour, week: reading.week,
                  resetAvailableCount: reading.resetAvailableCount,
                  resetCredits: reading.resetCredits,
                  observedAt: now,
                  message: reading.hasQuotaWindows ? nil : "额度数据未提供", planType: reading.planType)
    }
}

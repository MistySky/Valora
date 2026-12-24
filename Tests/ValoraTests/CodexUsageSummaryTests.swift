import AppKit
import Synchronization
import XCTest
@testable import Valora

/// Quota parsing, notch formatting and the read-only provider lifecycle.
@MainActor
final class CodexUsageSummaryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13 UTC
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }
    private var locale: Locale { Locale(identifier: "zh_Hans_CN") }

    private func snapshot(used5h: Double?, reset5h: Date?, usedWeek: Double?, resetWeek: Date?,
                          credits: Int?) -> CodexUsageSnapshot {
        CodexUsageSnapshot(
            status: .ready,
            fiveHour: used5h.map { CodexQuotaWindow(usedPercent: $0, resetsAt: reset5h) },
            week: usedWeek.map { CodexQuotaWindow(usedPercent: $0, resetsAt: resetWeek) },
            resetAvailableCount: credits,
            resetCredits: [],
            observedAt: now,
            message: nil)
    }

    // MARK: - Remaining-quota semantics

    func testRemainingPercentIsDerivedFromUsed() {
        let snap = snapshot(used5h: 21, reset5h: now, usedWeek: 3, resetWeek: now, credits: 2)
        XCTAssertEqual(CodexUsageSummaryFormatter.percent(snap.fiveHour?.remainingPercent), "79%")
        XCTAssertEqual(CodexUsageSummaryFormatter.percent(snap.week?.remainingPercent), "97%")
    }

    func testUnknownValuesNeverRenderAsZero() {
        let snap = snapshot(used5h: nil, reset5h: nil, usedWeek: nil, resetWeek: nil, credits: nil)
        XCTAssertEqual(CodexUsageSummaryFormatter.percent(snap.fiveHour?.remainingPercent), "—")
        XCTAssertEqual(CodexUsageSummaryFormatter.percent(snap.week?.remainingPercent), "—")
        XCTAssertEqual(CodexUsageSummaryFormatter.resetCredits(snap), "重置卡 —")
    }

    func testZeroUsedRendersFullRemaining() {
        let snap = snapshot(used5h: 0, reset5h: now, usedWeek: 100, resetWeek: now, credits: 0)
        XCTAssertEqual(CodexUsageSummaryFormatter.percent(snap.fiveHour?.remainingPercent), "100%")
        XCTAssertEqual(CodexUsageSummaryFormatter.percent(snap.week?.remainingPercent), "0%")
        XCTAssertEqual(CodexUsageSummaryFormatter.resetCredits(snap), "重置卡 0 张")
    }

    // MARK: - Parser fixtures

    func testParserKeepsUsedAndRemainingApart() throws {
        let json = """
        {"rateLimits":{"primary":{"usedPercent":21,"windowDurationMins":300},
                       "secondary":{"usedPercent":3,"windowDurationMins":10080}},
         "rateLimitResetCredits":{"availableCount":2}}
        """
        let reading = try CodexRateLimitsParser.parse(data: Data(json.utf8), now: now)
        XCTAssertEqual(reading.fiveHour?.usedPercent, 21)
        XCTAssertEqual(reading.fiveHour?.remainingPercent, 79)
        XCTAssertEqual(reading.week?.usedPercent, 3)
        XCTAssertEqual(reading.week?.remainingPercent, 97)
        XCTAssertEqual(reading.resetAvailableCount, 2)
    }

    func testParserDoesNotTreatMissingCreditsAsZero() throws {
        let json = #"{"rateLimits":{"primary":{"usedPercent":50,"windowDurationMins":300}}}"#
        let reading = try CodexRateLimitsParser.parse(data: Data(json.utf8), now: now)
        XCTAssertNil(reading.resetAvailableCount)
        let snap = CodexUsageSnapshot(reading: reading, now: now)
        XCTAssertEqual(CodexUsageSummaryFormatter.resetCredits(snap), "重置卡 —")
    }

    // MARK: - Reset times

    func testNotchResetTimeIncludesDateAndTime() {
        let reset = calendar.date(byAdding: .day, value: 3, to: now)!
        XCTAssertEqual(CodexUsageSummaryFormatter.time(reset, calendar: calendar, locale: locale), "11/18 06:13")
        let midnight = calendar.startOfDay(for: reset)
        XCTAssertEqual(CodexUsageSummaryFormatter.time(midnight, calendar: calendar, locale: locale), "11/18 00:00")
        var utc = calendar
        utc.timeZone = .gmt
        XCTAssertEqual(CodexUsageSummaryFormatter.time(midnight, calendar: utc, locale: locale), "11/17 16:00")
        XCTAssertEqual(CodexUsageSummaryFormatter.time(nil, calendar: calendar, locale: locale), "—")
    }

    // MARK: - Memory formats

    func testMemoryRemainingAlwaysKeepsOneDecimal() {
        let gib: UInt64 = 1_073_741_824
        XCTAssertEqual(UIStyle.memoryRemainingString(9 * gib), "9.0 GB")
        XCTAssertEqual(UIStyle.memoryRemainingString(9 * gib + gib / 5), "9.2 GB")
        XCTAssertEqual(UIStyle.memoryRemainingString(10 * gib), "10.0 GB")
    }

    func testMemoryTotalStaysWhole() {
        let gib: UInt64 = 1_073_741_824
        XCTAssertEqual(UIStyle.memoryCapacityString(32 * gib), "32 GB")
        XCTAssertNotEqual(UIStyle.memoryCapacityString(32 * gib), "32.0 GB")
    }

    // MARK: - Provider lifecycle

    private final class ManualScheduler: CodexRefreshScheduling {
        private(set) var tokens: [ManualToken] = []
        func schedule(after interval: TimeInterval,
                      action: @escaping @MainActor () -> Void) -> any CodexScheduledRefresh {
            let token = ManualToken(interval: interval, action: action)
            tokens.append(token)
            return token
        }
    }

    private final class ManualToken: CodexScheduledRefresh {
        let interval: TimeInterval
        let action: @MainActor () -> Void
        private(set) var cancelled = false
        init(interval: TimeInterval, action: @escaping @MainActor () -> Void) {
            self.interval = interval
            self.action = action
        }
        func cancel() { cancelled = true }
        func fire() { action() }
    }

    private final class Clock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_700_000_000))
        var now: Date { time.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { time.withLock { $0.addTimeInterval(seconds) } }
    }

    @MainActor private final class Reader {
        var pending: CheckedContinuation<CodexRateLimits, any Error>?
        func read() async throws -> CodexRateLimits {
            try await withCheckedThrowingContinuation { pending = $0 }
        }
        func finish(_ result: Result<CodexRateLimits, any Error>) {
            let waiting = pending
            pending = nil
            waiting?.resume(with: result)
        }
    }

    private func waitFor(_ condition: @MainActor () -> Bool, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(condition(), line: line)
    }

    private func reading(week: Double? = nil, reset: Date? = nil, creditExpiry: Date? = nil) -> CodexRateLimits {
        CodexRateLimits(fiveHour: nil, week: week.map { CodexQuotaWindow(usedPercent: $0, resetsAt: reset) },
                        resetAvailableCount: nil, resetCredits: creditExpiry.map { [CodexResetCredit(id: "1", expiresAt: $0)] } ?? [],
                        observedAt: now)
    }

    func testExpandedOnlyReopenShowsFreshQuotaImmediatelyAndRevalidatesOlderReadingInPlace() async {
        let clock = Clock()
        let scheduler = ManualScheduler()
        let reader = Reader()
        let provider = CodexUsageProvider(readLimits: { try await reader.read() }, now: { clock.now }, scheduler: scheduler)
        provider.start()
        await waitFor { reader.pending != nil }
        reader.finish(.success(reading(week: 49)))
        await waitFor { !provider.isRefreshing }
        let saved = provider.snapshot
        let oldTimer = scheduler.tokens.last
        provider.suspend()
        provider.suspend()
        XCTAssertEqual(provider.snapshot, .initial)
        XCTAssertEqual(oldTimer?.cancelled, true)
        oldTimer?.fire()
        clock.advance(10)
        provider.start()
        provider.refreshOnOpen()
        oldTimer?.fire()
        XCTAssertEqual(provider.snapshot, saved)
        XCTAssertEqual(provider.requestCount, 1)
        XCTAssertEqual(scheduler.tokens.last?.interval, 170)
        scheduler.tokens.last?.fire()
        await waitFor { reader.pending != nil }
        provider.suspend()
        clock.advance(5)
        provider.start()
        let resumedTimer = scheduler.tokens.last
        XCTAssertEqual(resumedTimer?.interval, 165)
        reader.finish(.success(reading(week: 99)))
        await waitFor { !provider.isRefreshing }
        XCTAssertEqual(provider.snapshot, saved)
        XCTAssertTrue(scheduler.tokens.last === resumedTimer)
        XCTAssertEqual(resumedTimer?.cancelled, false)
        provider.suspend()
        clock.advance(35)
        provider.start()
        XCTAssertEqual(provider.snapshot, saved)
        XCTAssertTrue(provider.isRefreshing)
        provider.refreshOnOpen()
        XCTAssertEqual(provider.requestCount, 3)
        await waitFor { reader.pending != nil }
        reader.finish(.success(reading(week: 51)))
        await waitFor { provider.snapshot.week?.usedPercent == 51 }
        provider.stop()
    }

    func testSuspendedReadingsExpireAtTheFirstServiceBoundaryOrSamplingDeadline() async {
        let expiry = now.addingTimeInterval(12)
        for (value, elapsed) in [(reading(week: 51, reset: expiry), 12.0),
                                 (reading(week: 51, creditExpiry: expiry), 12.0),
                                 (reading(week: 51), 180.0)] {
            let clock = Clock()
            let provider = CodexUsageProvider(readLimits: { value }, now: { clock.now }, scheduler: ManualScheduler())
            provider.start()
            await waitFor { !provider.isRefreshing }
            provider.suspend()
            clock.advance(elapsed)
            provider.start()
            XCTAssertEqual(provider.snapshot.status, .loading)
            XCTAssertEqual(provider.requestCount, 2)
            provider.stop()
        }
    }

    func testStopWhileSuspendedForgetsCacheAndRejectsAnEarlierInFlightResult() async {
        let clock = Clock()
        let reader = Reader()
        let provider = CodexUsageProvider(readLimits: { try await reader.read() }, now: { clock.now }, scheduler: ManualScheduler())
        provider.start()
        await waitFor { reader.pending != nil }
        reader.finish(.success(reading(week: 49)))
        await waitFor { !provider.isRefreshing }
        clock.advance(46)
        provider.refreshOnOpen()
        await waitFor { reader.pending != nil }
        provider.suspend()
        provider.stop()
        provider.stop()
        provider.start()
        XCTAssertFalse(provider.snapshot.hasSuccessfulData)
        XCTAssertEqual(provider.requestCount, 2)
        reader.finish(.success(reading(week: 99)))
        await waitFor { reader.pending != nil }
        XCTAssertEqual(provider.requestCount, 3)
        XCTAssertNil(provider.snapshot.week)
        XCTAssertEqual(provider.discardedCount, 1)
        reader.finish(.success(reading(week: 17)))
        await waitFor { provider.snapshot.week?.usedPercent == 17 }
        provider.stop()
    }

    func testReopenAfterRefreshTimeoutKeepsRecentQuotaWhileWaitingToRetry() async {
        let clock = Clock()
        let scheduler = ManualScheduler()
        let reader = Reader()
        let provider = CodexUsageProvider(readLimits: { try await reader.read() }, now: { clock.now }, scheduler: scheduler)
        provider.start()
        await waitFor { reader.pending != nil }
        reader.finish(.success(reading(week: 49)))
        await waitFor { !provider.isRefreshing }
        clock.advance(46)
        provider.refreshOnOpen()
        await waitFor { reader.pending != nil }
        reader.finish(.failure(CodexUsageError.timeout))
        await waitFor { !provider.isRefreshing }
        provider.suspend()
        clock.advance(15)
        provider.start()
        provider.refreshOnOpen()
        XCTAssertEqual(provider.snapshot.week?.usedPercent, 49)
        XCTAssertEqual(provider.requestCount, 2)
        XCTAssertEqual(scheduler.tokens.last?.interval, 45)
        provider.stop()
    }

    func testAccountRejectionDropsQuotaAndReopeningRespectsRemainingFailureCooldown() async {
        let clock = Clock()
        let scheduler = ManualScheduler()
        let reader = Reader()
        let provider = CodexUsageProvider(readLimits: { try await reader.read() }, now: { clock.now }, scheduler: scheduler)
        provider.start()
        await waitFor { reader.pending != nil }
        reader.finish(.success(reading(week: 49)))
        await waitFor { !provider.isRefreshing }
        clock.advance(46)
        provider.refreshOnOpen()
        await waitFor { reader.pending != nil }
        reader.finish(.failure(CodexUsageError.notSignedIn))
        await waitFor { !provider.isRefreshing }
        XCTAssertNil(provider.snapshot.week)
        provider.suspend()
        clock.advance(15)
        provider.start()
        provider.refreshOnOpen()
        XCTAssertEqual(provider.snapshot.status, .notSignedIn)
        XCTAssertEqual(provider.requestCount, 2)
        XCTAssertEqual(scheduler.tokens.last?.interval, 45)
        provider.stop()
    }

    func testEmptyResponseRechecksAtFreshnessDeadlineAfterReopening() async {
        let clock = Clock()
        let scheduler = ManualScheduler()
        let empty = reading()
        let provider = CodexUsageProvider(readLimits: { empty }, now: { clock.now }, scheduler: scheduler)
        provider.start()
        await waitFor { !provider.isRefreshing }
        provider.suspend()
        clock.advance(20)
        provider.start()
        provider.refreshOnOpen()
        XCTAssertFalse(provider.snapshot.hasMonitorDetail)
        XCTAssertEqual(provider.requestCount, 1)
        XCTAssertEqual(scheduler.tokens.last?.interval, 25)
        scheduler.tokens.last?.fire()
        XCTAssertEqual(provider.requestCount, 2)
        provider.stop()
    }

    func testStoppedQuotaProviderReleasesBeforeReadReturns() async {
        let reader = Reader()
        let scheduler = ManualScheduler()
        var provider: CodexUsageProvider? = CodexUsageProvider(
            readLimits: { try await reader.read() }, scheduler: scheduler)
        weak let released = provider
        provider?.start()
        await waitFor { reader.pending != nil }
        provider?.stop()
        provider = nil
        XCTAssertNil(released)
        reader.finish(.success(reading(week: 49)))
        await Task.yield()
        XCTAssertTrue(scheduler.tokens.isEmpty)
    }

    func testReleasingQuotaProviderCancelsRefreshWithoutWaitingForTimer() async {
        let reader = Reader()
        let scheduler = ManualScheduler()
        var provider: CodexUsageProvider? = CodexUsageProvider(
            readLimits: { try await reader.read() }, scheduler: scheduler)
        weak let released = provider
        provider?.start()
        await waitFor { reader.pending != nil }
        reader.finish(.success(reading(week: 49)))
        await waitFor { scheduler.tokens.count == 1 }
        provider = nil
        XCTAssertNil(released)
        XCTAssertEqual(scheduler.tokens.first?.cancelled, true)
    }

    func testStopCancelsTheScheduledRefreshAndIgnoresTheOldCallback() async {
        let scheduler = ManualScheduler()
        let counter = Counter()
        let provider = CodexUsageProvider(readLimits: {
            await counter.increment()
            return CodexRateLimits(fiveHour: CodexQuotaWindow(usedPercent: 21, resetsAt: nil),
                                   week: nil, resetAvailableCount: 2, resetCredits: [],
                                   observedAt: Date())
        }, now: { Date() }, refreshInterval: 180, freshnessInterval: 45,
           scheduler: scheduler)
        provider.start()
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(provider.snapshot.fiveHour?.usedPercent, 21)
        let tokens = scheduler.tokens
        provider.stop()
        XCTAssertTrue(tokens.allSatisfy(\.cancelled), "stop must cancel scheduled refreshes")
        let before = await counter.value
        for token in tokens { token.fire() }
        try? await Task.sleep(nanoseconds: 150_000_000)
        let after = await counter.value
        XCTAssertEqual(before, after, "an old scheduled callback must not read after stop")
        XCTAssertFalse(provider.isRunningForTest)
    }

    private actor Counter {
        private(set) var value = 0
        func increment() { value += 1 }
    }
}

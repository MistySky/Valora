import Foundation
import ReferenceCore

/// One pass per track. Only a genuine word timeline ends the search early.
actor MultiSourceLyrics: LyricsProviding {
    static let budget: TimeInterval = 30
    private let client: any LyricsHTTPClient
    private let cache: LyricsCache
    private let now: @Sendable () -> Date
    private enum Provider: Hashable {
        case qq
        case alternate(AlternateLyrics.Source)
    }
    private var unavailableUntil: [Provider: Date] = [:]
    private var failedOnce = Set<Provider>()

    init(client: any LyricsHTTPClient = URLSessionLyricsHTTPClient(),
         cache: LyricsCache = LyricsCache(), now: @escaping @Sendable () -> Date = Date.init) {
        self.client = client
        self.cache = cache
        self.now = now
    }

    func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult {
        try await lyrics(for: request) { _ in }
    }

    func lyrics(for request: LyricsRequest,
                preview: @MainActor @Sendable (LyricTimeline) -> Void) async throws -> LyricsFetchResult {
        try Task.checkCancellation()
        let key = QQMusicLyricsService.cacheKey(request)
        let cached = await cache.get(key)
        try Task.checkCancellation()
        var best: LyricsFetchResult?
        if let cached {
            switch cached.result {
            case .wordTimed(let timeline) where AlternateTiming.isWordLevel(timeline):
                return cached.result
            case .timed(let timeline), .wordTimed(let timeline):
                if cached.checkedWordCoverage == true,
                   let retry = cached.retryWordTimingAfter, retry > now() { return cached.result }
                best = cached.result
                await preview(timeline)
            default: break
            }
        }
        guard !request.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !request.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return best ?? .noLyrics
        }
        let alternate = AlternateLyrics(client: client)
        let sources: [Provider] = [.qq] + AlternateLyrics.Source.allCases.map(Provider.alternate)
        var empty: LyricsFetchResult = .noLyrics
        for source in sources {
            try Task.checkCancellation()
            if let until = unavailableUntil[source], until > now() { continue }
            // Kugou's LRC cannot improve existing lines. Go straight to YRC.
            if source == .alternate(.kugou), best != nil { continue }
            do {
                let value: LyricsFetchResult
                switch source {
                case .qq:
                    value = try await QQMusicLyricsService.fetch(request, client: client,
                        fallback: best, switchOnFailure: true).result
                case .alternate(let name):
                    value = try await alternate.fetch(name, request: request)
                }
                try Task.checkCancellation()
                failedOnce.remove(source)
                switch value {
                case .wordTimed(let timeline) where AlternateTiming.isWordLevel(timeline):
                    await cache.put(key, result: value)
                    return value
                case .wordTimed(let timeline):
                    if case .wordTimed = best { continue }
                    best = value
                    await preview(timeline)
                case .timed(let timeline) where best == nil:
                    best = value
                    await preview(timeline)
                case .instrumental, .unsynchronized:
                    empty = value
                default: break
                }
            } catch LyricsFetchError.noMatch {
                failedOnce.remove(source)
            } catch {
                try Task.checkCancellation()
                if !failedOnce.insert(source).inserted {
                    unavailableUntil[source] = now().addingTimeInterval(30)
                    failedOnce.remove(source)
                }
            }
        }
        try Task.checkCancellation()
        if let best {
            await cache.put(key, result: best,
                retryWordTimingAfter: now().addingTimeInterval(QQMusicLyricsService.wordTimingCooldown),
                checkedWordCoverage: true)
            return best
        }
        return empty
    }
}

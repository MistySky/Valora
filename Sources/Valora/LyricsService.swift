import Foundation
import ReferenceCore

protocol LyricsHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, Int)
}

actor URLSessionLyricsHTTPClient: LyricsHTTPClient {
    private var session: URLSession?

    /// A disk-cache hit requires no network session or URL response cache.
    private func currentSession() -> URLSession {
        if let session { return session }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        self.session = session
        return session
    }

    deinit { session?.invalidateAndCancel() }

    func data(for request: URLRequest) async throws -> (Data, Int) {
        try Task.checkCancellation()
        let (data, response) = try await currentSession().data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LyricsFetchError.invalidResponse
        }
        return (data, http.statusCode)
    }
}

protocol LyricsProviding: Sendable {
    func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult
}

/// Production QQ Music lyrics service. It reuses the V0010 evaluators so
/// HTTP/API failures are rejected before any lyric classification, then tries
/// real QRC word timing first and falls back to timed LRC. No local QQ database,
/// account, cookie or script subprocess is used. QRC decoding is the MIT-
/// licensed QQMusicDecoder Swift adaptation in `QQMusicQRC`.
actor QQMusicLyricsService: LyricsProviding {
    private typealias Fetch = (result: LyricsFetchResult, retryWordTiming: Bool)
    private struct InFlight {
        let id: UInt64
        let task: Task<Fetch, Error>
    }

    private let client: any LyricsHTTPClient
    private let cache: LyricsCache
    private let now: @Sendable () -> Date
    static let wordTimingCooldown: TimeInterval = 300
    private var inFlight: [LyricsRequest: InFlight] = [:]
    private var nextID: UInt64 = 0

    init(client: any LyricsHTTPClient = URLSessionLyricsHTTPClient(),
         cache: LyricsCache = LyricsCache(),
         now: @escaping @Sendable () -> Date = Date.init) {
        self.client = client
        self.cache = cache
        self.now = now
    }

    func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult {
        try Task.checkCancellation()
        let key = request.identity.cacheKey
        let cached = await cache.get(key)
        try Task.checkCancellation()
        if let cached, (cached.retryWordTimingAfter ?? .distantFuture) > now() {
            return cached.result
        }

        // A canceled old A must not be joined by a fresh A. The ID check below
        // also prevents an old completion from deleting the replacement entry.
        if let existing = inFlight[request], !existing.task.isCancelled {
            let shared = try await existing.task.value
            try Task.checkCancellation()
            return shared.result
        }
        if inFlight[request]?.task.isCancelled == true { inFlight[request] = nil }

        nextID &+= 1
        let id = nextID
        let task = Task { [client] in
            if let cached {
                return try await Self.recheck(request, fallback: cached.result, client: client)
            }
            return try await Self.fetch(request, client: client)
        }
        inFlight[request] = InFlight(id: id, task: task)
        do {
            let fetched = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, !task.isCancelled,
                  inFlight[request]?.id == id else {
                if inFlight[request]?.id == id { inFlight[request] = nil }
                throw CancellationError()
            }
            inFlight[request] = nil
            let retry = fetched.retryWordTiming ? now().addingTimeInterval(Self.wordTimingCooldown) : nil
            await cache.put(key, result: fetched.result, retryWordTimingAfter: retry)
            return fetched.result
        } catch {
            if inFlight[request]?.id == id { inFlight[request] = nil }
            throw error
        }
    }

    // A later request can upgrade provisional lines, without polling during a
    // song or discarding usable lyrics if the service is still unavailable.
    private static func recheck(_ request: LyricsRequest, fallback: LyricsFetchResult,
                                client: any LyricsHTTPClient) async throws -> Fetch {
        try Task.checkCancellation()
        let attempt = Task { try await fetch(request, client: client, fallback: fallback) }
        do {
            return try await LyricsDeadlineRace.resolve(attempt, within: 1)
        } catch {
            try Task.checkCancellation()
            return (fallback, true)
        }
    }

    private static func fetch(_ request: LyricsRequest, client: any LyricsHTTPClient,
                              fallback: LyricsFetchResult? = nil) async throws -> Fetch {
        try Task.checkCancellation()
        let searchURL = try makeSearchURL(request)
        let (searchData, searchStatus) = try await client.data(for: URLRequest(url: searchURL))
        guard !Task.isCancelled else { throw CancellationError() }
        switch QQMusicSearchEvaluator.evaluate(status: searchStatus, data: searchData) {
        case .failure:
            throw LyricsFetchError.requestFailed
        case .success(let candidates):
            switch QQMusicMatcher.match(QQMusicSample(title: request.title, artist: request.artist,
                                                       album: request.album, duration: request.duration),
                                        candidates: candidates) {
            case .noMatch:
                throw LyricsFetchError.noMatch
            case .matched(let candidate):
                guard !Task.isCancelled else { throw CancellationError() }
                // A match without a numeric ID can still serve LRC via songmid,
                // but tells us nothing about the presence of word timings.
                var retryWordTiming = candidate.songID == nil
                if let songID = candidate.songID {
                    do {
                        if let words = try await fetchQRC(songID: songID, client: client) {
                            return (words, false)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        retryWordTiming = true
                    }
                }
                try Task.checkCancellation()
                if let fallback { return (fallback, retryWordTiming) }
                let lyricURL = try makeLyricURL(songmid: candidate.songmid)
                var lyricRequest = URLRequest(url: lyricURL)
                lyricRequest.setValue("https://y.qq.com/portal/player.html", forHTTPHeaderField: "Referer")
                let (lyricData, lyricStatus) = try await client.data(for: lyricRequest)
                switch QQMusicLyricEvaluator.evaluate(status: lyricStatus, data: lyricData) {
                case .failure:
                    throw LyricsFetchError.requestFailed
                case .noLyrics:
                    return (.noLyrics, false)
                case .instrumental:
                    return (.instrumental, false)
                case .plainText:
                    return (.unsynchronized, false)
                case .timedLRC(let lines, _):
                    return (.timed(LyricTimeline(lines: lines)), retryWordTiming)
                }
            }
        }
    }

    private static func fetchQRC(songID: Int64,
                                 client: any LyricsHTTPClient) async throws -> LyricsFetchResult? {
        var request = URLRequest(url: URL(string: "https://c.y.qq.com/qqmusic/fcgi-bin/lyric_download.fcg")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("Valora/0.1", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data("version=15&miniversion=82&lrctype=4&musicid=\(songID)".utf8)
        let (data, status) = try await client.data(for: request)
        try Task.checkCancellation()
        guard let hex = try QQMusicQRCEvaluator.contentHex(status: status, data: data) else { return nil }
        guard let decrypted = QQMusicQRC.decrypt(hex: hex),
              let lines = QQMusicQRC.parseLyrics(decrypted: decrypted), !lines.isEmpty else {
            throw LyricsFetchError.invalidResponse
        }
        return .wordTimed(LyricTimeline(lines: lines))
    }

    private static func makeSearchURL(_ request: LyricsRequest) throws -> URL {
        var components = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp")!
        components.queryItems = [
            URLQueryItem(name: "w", value: "\(request.title) \(request.artist)"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "n", value: "10"),
            URLQueryItem(name: "p", value: "1"),
            URLQueryItem(name: "new_json", value: "1")
        ]
        guard let url = components.url else { throw LyricsFetchError.invalidResponse }
        return url
    }

    private static func makeLyricURL(songmid: String) throws -> URL {
        var components = URLComponents(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg")!
        components.queryItems = [
            URLQueryItem(name: "songmid", value: songmid),
            URLQueryItem(name: "g_tk", value: "5381"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "nobase64", value: "1")
        ]
        guard let url = components.url else { throw LyricsFetchError.invalidResponse }
        return url
    }
}

/// QA-only provider: no network, no player, no system writes.
struct StaticLyricsProvider: LyricsProviding {
    let result: LyricsFetchResult
    func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult { result }
}

struct NoLyricsProvider: LyricsProviding {
    func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult { .noLyrics }
}

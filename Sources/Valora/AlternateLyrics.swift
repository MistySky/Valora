import Foundation
import ReferenceCore

struct AlternateLyrics: Sendable {
    enum Source: CaseIterable, Sendable { case lrclib, kugou, netease }
    let client: any LyricsHTTPClient
    private typealias Row = [String: Any]

    private func json(_ endpoint: String, _ parameters: [String: String]) async throws -> Any {
        try Task.checkCancellation()
        guard var parts = URLComponents(string: endpoint) else { throw LyricsFetchError.invalidResponse }
        parts.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw LyricsFetchError.invalidResponse }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.setValue("Valora/2.0.5 (https://github.com/MistySky/Valora)", forHTTPHeaderField: "User-Agent")
        let (data, status) = try await client.data(for: req)
        try Task.checkCancellation()
        guard status == 200, data.count <= 8 * 1024 * 1024 else { throw LyricsFetchError.requestFailed }
        return try JSONSerialization.jsonObject(with: data)
    }

    func fetch(_ source: Source, request: LyricsRequest) async throws -> LyricsFetchResult {
        switch source {
        case .lrclib:
            let rows = try await json("https://lrclib.net/api/search",
                                      ["track_name": request.title, "artist_name": request.artist]) as? [Row]
            guard let rows else { throw LyricsFetchError.invalidResponse }
            let matches = rows.filter {
                matchesTrack(request, title: $0["trackName"], artist: $0["artistName"],
                             album: $0["albumName"], seconds: $0["duration"] as? Double)
            }
            var fallback: LyricsFetchResult?
            for row in matches {
                if let raw = row["lyricsfile"] as? String, let words = AlternateTiming.lyricsfile(raw) {
                    if AlternateTiming.isWordLevel(words) { return .wordTimed(words) }
                    if case .wordTimed = fallback { continue }
                    fallback = .wordTimed(words)
                }
                if fallback == nil { fallback = timed(row["syncedLyrics"] as? String) }
            }
            guard let fallback else { throw LyricsFetchError.noMatch }
            return fallback

        case .kugou:
            let duration = request.duration.isFinite && request.duration > 0 && request.duration < 86400
                ? Int((request.duration * 1000).rounded()) : 0
            let response = try await json("https://lyrics.kugou.com/search",
                ["ver":"1", "man":"yes", "client":"pc", "keyword":request.title + " " + request.artist,
                 "duration":String(duration)]) as? Row
            guard let rows = response?["candidates"] as? [Row] else { throw LyricsFetchError.invalidResponse }
            guard let row = rows.first(where: { row in
                let seconds = (row["duration"] as? Double).map { $0 / 1000 }
                // Some results have the two fields reversed. Require both to match.
                return matchesTrack(request, title: row["song"], artist: row["singer"], seconds: seconds)
                    || matchesTrack(request, title: row["singer"], artist: row["song"], seconds: seconds)
            }), let id = row["id"] as? String, let key = row["accesskey"] as? String else {
                throw LyricsFetchError.noMatch
            }
            let download = try await json("https://lyrics.kugou.com/download",
                ["ver":"1", "client":"pc", "id":id, "accesskey":key, "fmt":"lrc", "charset":"utf8"]) as? Row
            guard let content = download?["content"] as? String, let data = Data(base64Encoded: content),
                  let result = timed(String(data: data, encoding: .utf8)) else { throw LyricsFetchError.noMatch }
            return result

        case .netease:
            let response = try await json("https://music.163.com/api/search/get/",
                ["s":request.title + " " + request.artist, "type":"1", "limit":"10", "offset":"0"]) as? Row
            guard let result = response?["result"] as? Row else { throw LyricsFetchError.invalidResponse }
            let rows = result["songs"] as? [Row] ?? []
            guard let row = rows.first(where: { row in
                let names = (row["artists"] as? [Row])?.compactMap { $0["name"] as? String }
                return matchesTrack(request, title: row["name"], artist: names?.joined(separator: "/"),
                                    album: (row["album"] as? Row)?["name"],
                                    seconds: (row["duration"] as? Double).map { $0 / 1000 })
            }), let id = row["id"] as? Int64 else { throw LyricsFetchError.noMatch }
            let lyrics = try await json("https://music.163.com/api/song/lyric",
                ["id":String(id), "lv":"-1", "kv":"-1", "tv":"-1", "yv":"-1"]) as? Row
            for field in ["yrc", "klyric"] {
                if let raw = (lyrics?[field] as? Row)?["lyric"] as? String,
                   let words = AlternateTiming.yrc(raw) { return .wordTimed(words) }
            }
            guard let value = timed((lyrics?["lrc"] as? Row)?["lyric"] as? String) else {
                throw LyricsFetchError.noMatch
            }
            return value
        }
    }

    private func timed(_ raw: String?) -> LyricsFetchResult? {
        guard let raw, case .timed(let lines, _) = LRCParser.parse(raw),
              lines.contains(where: { !$0.text.isEmpty }) else { return nil }
        return .timed(LyricTimeline(lines: lines))
    }

    private func matchesTrack(_ request: LyricsRequest, title: Any?, artist: Any?,
                              album: Any? = nil, seconds: Double?) -> Bool {
        guard let title = title as? String, let artist = artist as? String,
              let seconds, seconds > 0 else { return false }
        func simplified(_ s: String) -> String {
            s.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? s
        }
        let album = album as? String ?? ""
        guard !album.isEmpty || request.duration > 0 else { return false }
        let sample = QQMusicSample(title: simplified(request.title), artist: simplified(request.artist),
                                   album: album.isEmpty ? "" : simplified(request.album),
                                   duration: request.duration > 0 ? request.duration : nil)
        let item = QQMusicCandidate(songmid: "candidate", title: simplified(title),
                                    artist: simplified(artist), album: simplified(album), duration: seconds)
        if case .matched = QQMusicMatcher.match(sample, candidates: [item]) { return true }
        return false
    }
}

import XCTest
import ReferenceCore
@testable import Valora

private actor ScriptedLyrics: LyricsHTTPClient {
    var hosts: [String] = []
    var steps: [(Int, String)]
    init(_ steps: [(Int, String)]) { self.steps = steps }
    func data(for request: URLRequest) async throws -> (Data, Int) {
        hosts.append(request.url!.host!)
        guard !steps.isEmpty else { throw LyricsFetchError.requestFailed }
        let (status, text) = steps.removeFirst()
        if status == -2 { try await Task.sleep(for: .seconds(5)) }
        if status == -1 { throw URLError(.timedOut) }
        return (Data(text.utf8), status)
    }
}

@MainActor
final class MultiSourceLyricsTests: XCTestCase {
    let request = LyricsRequest(title: "Song", artist: "Singer", album: "A", duration: 200)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let empty = (200, #"{"code":0,"data":{"song":{"list":[]}}}"#)
    let lines = (200, #"[{"trackName":"Song","artistName":"Singer","duration":200,"syncedLyrics":"[00:01]first"}]"#)
    let words = (200, #"[{"trackName":"Song","artistName":"Singer","duration":200,"lyricsfile":"lines:\n- text: Hi\n  start_ms: 1000\n  end_ms: 1600\n  words:\n  - text: H\n    start_ms: 1000\n  - text: i\n    start_ms: 1200\nplain: |\n  Hi"}]"#)
    let qq = "c.y.qq.com"
    let lr = "lrclib.net"
    let kg = "lyrics.kugou.com"
    let ne = "music.163.com"
    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func service(_ client: ScriptedLyrics) -> MultiSourceLyrics {
        MultiSourceLyrics(client: client, cache: LyricsCache(directory: directory))
    }

    func testFirstFailureSwitchesSourceAndDiskHit() async throws {
        let client = ScriptedLyrics([(500,""),words])
        let value = try await service(client).lyrics(for: request)
        guard case .wordTimed(let timeline) = value else { return XCTFail() }
        XCTAssertEqual(timeline.lines.first?.words.map(\.duration), [0.2,0.4])
        let replay = try await service(client).lyrics(for: request)
        XCTAssertEqual(value, replay)
        let calls = await client.hosts
        XCTAssertEqual(calls, [qq,lr])
    }

    func testNoMatchAndUpgradeFromLastSource() async throws {
        let client = ScriptedLyrics([empty, lines,
            (200,#"{"result":{"songs":[{"name":"Song","artists":[{"name":"Singer"}],"id":12,"duration":200000}]}}"#),
            (200,#"{"yrc":{"lyric":"[1000,500](1000,300,0)A(1300,200,0)B"}}"#)])
        var previews = [String]()
        let value = try await service(client).lyrics(for: request) { previews.append($0.lines[0].text) }
        XCTAssertEqual(previews, ["first"])
        guard case .wordTimed(let timeline) = value else { return XCTFail() }
        XCTAssertEqual(timeline.lines.first?.words.last?.start, 1.3)
        let calls = await client.hosts
        XCTAssertEqual(calls, [qq,lr,ne,ne])
    }

    func testWrongVersionsSkippedKugouReversedFieldsAndLineSurvives() async throws {
        let bad = #"[{"trackName":"Song (Live)","artistName":"Singer","duration":200,"syncedLyrics":"[00:01]bad"},{"trackName":"Song","artistName":"Singer","duration":150,"syncedLyrics":"[00:01]bad"}]"#
        let data = Data("[00:02]right".utf8).base64EncodedString()
        let client = ScriptedLyrics([(403,""),(200,bad),
            (200,#"{"candidates":[{"song":"Singer","singer":"Song","duration":201000,"id":"1","accesskey":"k"}]}"#),
            (200,"{\"content\":\"\(data)\"}"),(503,"")])
        let value = try await service(client).lyrics(for: request)
        guard case .timed(let timeline) = value else { return XCTFail() }
        XCTAssertEqual(timeline.lines.first?.text, "right")
        let calls = await client.hosts
        XCTAssertEqual(calls, [qq,lr,kg,kg,ne])
    }

    func testCancelDuringLookupStopsAllRequests() async throws {
        let client = ScriptedLyrics([(-2,""),words])
        let sut = service(client)
        let task = Task { try await sut.lyrics(for: request) }
        while await client.hosts.isEmpty { await Task.yield() }
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        let calls = await client.hosts
        XCTAssertEqual(calls, [qq])
    }

    func testRejectInvalidWordTimings() {
        XCTAssertNil(AlternateTiming.yrc("[20,5](19,5,0)A"))
        XCTAssertNil(AlternateTiming.lyricsfile("lines:\n- text: A\n  start_ms: 2\n  words:\n  - text: A\n    start_ms: 2"))
    }
}

extension MultiSourceLyricsTests {
    func testQQStopsOnWords() async throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ReferenceCoreTests/Fixtures/qq-qrc-studio.hex")
        let hex = try String(contentsOf: fixture, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let search = #"{"code":0,"data":{"song":{"list":[{"mid":"x","id":1,"title":"Song","album":{"name":"A"},"singer":[{"name":"Singer"}],"interval":200}]}}}"#
        let client = ScriptedLyrics([(200,search),(200,"<result>0</result><content><![CDATA[" + hex + "]]></content>")])
        let value = try await service(client).lyrics(for: request)
        guard case .wordTimed(let timeline) = value else { return XCTFail() }
        XCTAssertEqual(timeline.lines.count, 63)
        let calls = await client.hosts
        XCTAssertEqual(calls, [qq,qq])
    }

    func testTimeoutAndQRCFailureSwitchImmediately() async throws {
        let search = #"{"code":0,"data":{"song":{"list":[{"mid":"x","id":1,"title":"Song","album":{"name":"A"},"singer":[{"name":"Singer"}],"interval":200}]}}}"#
        let client = ScriptedLyrics([(200,search),(-1,""),words])
        _ = try await service(client).lyrics(for: request)
        let calls = await client.hosts
        XCTAssertEqual(calls, [qq,qq,lr])
    }

    func testTwoFailuresCoolDownButDoNotCacheFailure() async throws {
        let emptySources = [(500,""),(200,"[]"),(200,#"{"candidates":[]}"#),(200,#"{"result":{}}"#)]
        let client = ScriptedLyrics(emptySources + emptySources + [words])
        let sut = service(client)
        for _ in 0..<2 {
            let first = try await sut.lyrics(for: request)
            XCTAssertEqual(first, .noLyrics)
        }
        let last = try await sut.lyrics(for: request)
        guard case .wordTimed = last else { return XCTFail() }
        let calls = await client.hosts
        XCTAssertEqual(calls, [qq,lr,kg,ne,qq,lr,kg,ne,lr])
    }

    func testBuild130PhraseCacheShowsThenUpgradesWithoutLosingHighlight() async throws {
        let old = LyricTimeline(lines: [LyricLine(start: 1, text: "甲乙丙丁",
            words: [LyricWord(text: "甲乙丙丁", start: 1, duration: 1)])])
        let cache = LyricsCache(directory: directory)
        await cache.put(QQMusicLyricsService.cacheKey(request), result: .wordTimed(old))
        let client = ScriptedLyrics([(500,""),(200,"[]"),
            (200,#"{"result":{"songs":[{"name":"Song","artists":[{"name":"Singer"}],"id":12,"duration":200000}]}}"#),
            (200,#"{"yrc":{"lyric":"[1000,1000](1000,200,0)甲(1200,200,0)乙(1400,300,0)丙(1700,300,0)丁"}}"#)])
        var preview: LyricTimeline?
        let value = try await service(client).lyrics(for: request) { preview = $0 }
        XCTAssertEqual(preview, old)
        guard case .wordTimed(let timeline) = value else { return XCTFail() }
        XCTAssertEqual(timeline.wordProgress(in: timeline.lines[0], at: 1.3)?.index, 1)
        XCTAssertEqual(timeline.wordProgress(in: timeline.lines[0], at: 1.8)?.index, 3)
        let calls = await client.hosts
        XCTAssertEqual(calls, [qq,lr,ne,ne])
    }
}

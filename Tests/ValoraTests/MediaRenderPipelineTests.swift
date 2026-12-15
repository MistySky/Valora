import AppKit
import Combine
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class MediaRenderPipelineTests: XCTestCase {
    private final class FrameSource: MediaStreamProviding {
        var deliver: MediaFrameHandler?
        var onError: (@MainActor (String) -> Void)?
        func setFrameHandler(_ handler: MediaFrameHandler?) { deliver = handler }
        func start() {}
        func stop() {}
        func perform(_ arguments: [String], expected: SystemMediaSnapshot, requireSameTrack: Bool,
                     completion: @escaping @MainActor (Bool) -> Void) {
            XCTFail("A render must not issue a command")
        }
    }

    private func png(_ colors: [NSColor]) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let width = 32 / colors.count
        for (index, color) in colors.enumerated() {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: index * width, y: 0, width: width, height: 32))
        }
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func events(_ reports: [(String, Data?)]) throws -> Data {
        var data = Data()
        for (index, report) in reports.enumerated() {
            var payload: [String: Any] = [
                "bundleIdentifier": "test.render", "title": report.0,
                "durationMicros": 90_000_000, "elapsedTimeMicros": index * 1_000_000
            ]
            payload["artworkData"] = report.1?.base64EncodedString()
            data.append(try JSONSerialization.data(withJSONObject: [
                "type": "data", "diff": false, "payload": payload
            ]))
            data.append(10)
        }
        return data
    }

    /// Run the same bounded reader as the adapter, including a split JSON line.
    private func read(_ data: Data) async -> (frames: [MediaFrame?], attempts: [Int]) {
        await Task.detached {
            let split = data.count / 2
            var chunks = [Data(data.prefix(split)), Data(data.dropFirst(split))].makeIterator()
            var frames: [MediaFrame?] = []
            var attempts: [Int] = []
            SystemMediaSource.readFrames(readChunk: { chunks.next() ?? Data() }, prepare: { bytes in
                XCTAssertFalse(Thread.isMainThread)
                attempts.append(frames.count)
                return PreparedArtwork.prepare(bytes)
            }, emit: { frames.append($0) })
            return (frames, attempts)
        }.value
    }

    func testOrderedReaderReusesOneCoverAcrossGapsAndResetsAtStreamBoundaries() async throws {
        let red = try png([.red])
        let blue = try png([.blue])
        let input = try events([("A", red), ("A", nil), ("A", red), ("A", blue), ("A", red),
                                ("B", red), ("", nil), ("B", red), ("C", nil), ("B", red)])
        let result = await read(input)
        XCTAssertEqual(result.attempts, [0, 3, 4, 5, 7, 9])
        XCTAssertEqual(result.frames.map { $0?.snapshot.title },
                       ["A", "A", "A", "A", "A", "B", nil, "B", "C", "B"])
        for (index, frame) in result.frames.enumerated() where index != 6 {
            let frame = try XCTUnwrap(frame)
            XCTAssertNil(frame.snapshot.artwork)
            XCTAssertEqual(frame.snapshot.elapsed, Double(index))
            XCTAssertEqual(frame.snapshot.artworkDigest != nil, index != 1 && index != 8)
            XCTAssertEqual(frame.artwork != nil, index != 1 && index != 8)
        }
        let restarted = await read(try events([("B", red)]))
        XCTAssertEqual(restarted.attempts, [0])
    }

    func testFailureAndEmptyPayloadClearAndRetryWhileOmissionKeepsTheImage() async throws {
        let red = try png([.red])
        let broken = Data([1, 2, 3])
        let result = await read(try events([
            ("A", red), ("A", nil), ("A", broken), ("A", broken), ("A", red),
            ("A", Data()), ("A", red), ("B", nil)
        ]))
        XCTAssertEqual(result.attempts, [0, 2, 3, 4, 5, 6])
        XCTAssertEqual(result.frames.map { $0?.artworkByteCount },
                       [red.count, nil, 3, 3, red.count, 0, red.count, nil])
        try withModel { model in
            var previous: String?
            var visible: [Bool] = []
            for value in result.frames {
                let frame = try XCTUnwrap(value)
                model.applyArtwork(from: frame, trackChanged: previous != frame.snapshot.identity)
                previous = frame.snapshot.identity
                visible.append(model.artwork != nil)
            }
            XCTAssertEqual(visible, [true, true, false, false, true, false, true, false])
        }
    }

    func testPreparedCoverAndTrackMoveTogetherAndRejectRetiredDelivery() async throws {
        let red = try png([.red])
        let blue = try png([.blue])
        let frames = await read(try events([("A", red), ("A", red), ("B", blue)])).frames
        XCTAssertEqual(frames.count, 3)
        try withModel { model in
            let source = FrameSource()
            let controller = MediaController(model, system: source, tickScheduler: ManualMediaScheduler())
            controller.start()
            defer { controller.stop() }
            let old = try XCTUnwrap(source.deliver)
            old(frames[0])
            let first = try XCTUnwrap(model.artwork)
            let identity = model.artworkIdentity
            var updates = 0
            let subscription = model.objectWillChange.sink { updates += 1 }
            old(frames[1])
            subscription.cancel()
            XCTAssertTrue(model.artwork === first)
            XCTAssertEqual(model.elapsed, 1)
            XCTAssertEqual(updates, 0)
            controller.stop()
            XCTAssertNil(source.deliver)
            controller.start()
            source.deliver?(frames[2])
            XCTAssertEqual(model.title, "B")
            let second = try XCTUnwrap(model.artwork)
            XCTAssertNotEqual(model.artworkIdentity, identity)
            old(frames[0])
            old(nil)
            XCTAssertTrue(model.artwork === second)
            XCTAssertEqual(model.title, "B")
            XCTAssertEqual(model.elapsed, 2)
        }
    }

    func testTimelessReportUsesPreDecodeAnchorAndStateOnlyPauseKeepsPosition() throws {
        let art = try png([.blue]).base64EncodedString()
        func snapshot(playing: Bool) throws -> SystemMediaSnapshot {
            try XCTUnwrap(SystemMediaSnapshot([
                "bundleIdentifier": "test.render", "title": "Clock", "playing": playing,
                "durationMicros": 90_000_000, "elapsedTimeMicros": 4_000_000, "artworkData": art
            ]))
        }
        try withModel { model in
            let source = FrameSource()
            let controller = MediaController(model, system: source, tickScheduler: ManualMediaScheduler())
            controller.start()
            defer { controller.stop() }
            var builder = MediaFrame.Builder()
            let start = Date(timeIntervalSince1970: 1_000_000)
            source.deliver?(builder.frame(for: try snapshot(playing: true), receivedAt: start))
            XCTAssertEqual(model.progress.sampledAt, start)
            XCTAssertEqual(model.lyricsElapsed(at: start.addingTimeInterval(0.125)), 4.125)
            let pause = start.addingTimeInterval(0.25)
            source.deliver?(builder.frame(for: try snapshot(playing: false), receivedAt: pause))
            XCTAssertEqual(model.progress.sampledAt, pause)
            XCTAssertEqual(model.elapsed, 4.25)
            XCTAssertEqual(model.lyricsElapsed(at: pause.addingTimeInterval(1)), 4.25)
        }
    }

    func testStaleReaderSkipsPreparationAndDelivery() throws {
        let red = try png([.red])
        var input = try events([("A", red), ("B", red)])
        SystemMediaSource.readFrames(readChunk: {
            defer { input = Data() }
            return input
        }, isCurrent: { false }, prepare: { _ in
            XCTFail("A retired stream should skip image work")
            return nil
        }, emit: { _ in XCTFail("A retired stream should not enqueue frames") })
    }

    func testProgressAndLyricColorsKeepOrderingThresholdsAndFallbacks() throws {
        try withModel { model in
            for colors: [NSColor] in [[.white], [.black], [.blue, .white, .green, .red], [.clear]] {
                model.artwork = try XCTUnwrap(ArtworkImage.prepare(png(colors)))
                let expected = model.artworkColors.filter { ArtworkPalette.luminance($0) < 0.98 }
                XCTAssertEqual(model.progressColors, expected.map { Color(nsColor: $0) })
                if let first = model.artworkColors.first {
                    let accent = ArtworkPalette.luminance(first) < 0.22
                        ? NSColor(srgbRed: min(1, first.redComponent + 0.28),
                                  green: min(1, first.greenComponent + 0.28),
                                  blue: min(1, first.blueComponent + 0.28), alpha: 1)
                        : first
                    XCTAssertEqual(model.lyricsAccentColor, accent)
                } else {
                    XCTAssertEqual(model.lyricsAccentColor, NSColor.gray.withAlphaComponent(0.9))
                }
            }
            model.artwork = nil
            XCTAssertTrue(model.progressColors.isEmpty)
            XCTAssertEqual(model.lyricsAccentColor, NSColor.gray.withAlphaComponent(0.9))
        }
    }

    private func withModel(_ perform: (AppModel) throws -> Void) throws {
        let suite = "valora.media.render." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "enableNowPlaying")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        try perform(model)
    }
}

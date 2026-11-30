import AppKit
import ReferenceCore
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class HoverMonitorLayoutTests: XCTestCase {
    private let width = 345

    private var quota: CodexUsageSnapshot {
        var quota = CodexUsageSnapshot.initial
        let dates = ISO8601DateFormatter()
        quota.fiveHour = .init(usedPercent: 18, resetsAt: dates.date(from: "2099-11-27T11:00:00Z"))
        quota.week = .init(usedPercent: 40, resetsAt: dates.date(from: "2099-12-03T06:15:00Z"))
        quota.resetAvailableCount = 4
        quota.resetCredits = [.init(id: "sample", expiresAt: dates.date(from: "2099-12-01T23:08:00Z"))]
        return quota
    }

    private let device = AudioDevice(id: "fixture", name: "AirPods 3", left: 100, right: 100,
                                     single: nil, active: true, isAirPods: true, caseBattery: 46,
                                     productID: 0x2013, vendorID: 0x004C)

    private func bitmap(quota: CodexUsageSnapshot?, device: AudioDevice?,
                        height: Int, topSafeInset: Int = 0) throws -> NSBitmapImageRep {
        let view = IdleNotchMonitorView(quota: quota, device: device, topSafeInset: CGFloat(topSafeInset))
            .frame(width: CGFloat(width), height: CGFloat(height))
            .background(.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    }

    private func color(in image: NSBitmapImageRep, x: Int, y: Int) -> NSColor {
        image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) ?? .black
    }

    private func span(_ values: [Int]) throws -> ClosedRange<Int> {
        try XCTUnwrap(values.first)...XCTUnwrap(values.last)
    }

    private func mid(_ span: ClosedRange<Int>) -> Int {
        (span.upperBound + span.lowerBound) / 2
    }

    // Probe in the unfilled part of both tracks. Retain only lines spanning
    // nearly all the content width so text and footer controls never qualify.
    private func trackRows(in image: NSBitmapImageRep) throws -> [Int] {
        var groups: [ClosedRange<Int>] = []
        for y in 0..<image.pixelsHigh {
            let visible = { (x: Int) in
                let sample = self.color(in: image, x: x, y: y)
                return max(sample.redComponent, sample.greenComponent, sample.blueComponent) > 0.12
            }
            guard visible(280), (55...290).allSatisfy(visible) else { continue }
            if let group = groups.last, y == group.upperBound + 1 {
                groups[groups.count - 1] = group.lowerBound...y
            } else {
                groups.append(y...y)
            }
        }
        return groups.map(mid)
    }

    private func assertQuotaTracks(in image: NSBitmapImageRep, allowHeadphoneDivider: Bool) throws -> [Int] {
        let rows = try trackRows(in: image)
        if !allowHeadphoneDivider {
            XCTAssertEqual(rows.count, 2, "Only the two quota windows have a progress track")
        }
        var fills: [Int] = []
        var positions: [Int] = []
        for y in rows {
            let start = color(in: image, x: 60, y: y)
            let orange = start.redComponent > start.blueComponent + 0.25
                && start.redComponent > start.greenComponent + 0.12
            let green = start.greenComponent > start.redComponent + 0.25
            guard orange || green else { continue }
            let visible = (0..<width).filter { x in
                let sample = color(in: image, x: x, y: y)
                return max(sample.redComponent, sample.greenComponent, sample.blueComponent) > 0.12
            }
            let track = try span(visible)
            XCTAssertEqual(track.count, 252, accuracy: 2)
            XCTAssertEqual(mid(track), width / 2, accuracy: 1)

            let fill = track.filter { x in
                let sample = color(in: image, x: x, y: y)
                return orange ? sample.redComponent > sample.blueComponent + 0.25
                    : sample.greenComponent > sample.redComponent + 0.25
            }
            fills.append(orange ? 18 : 40)
            positions.append(y)
            XCTAssertEqual(Double(fill.count) / Double(track.count), orange ? 0.18 : 0.40, accuracy: 0.015)
        }
        XCTAssertEqual(fills, [18, 40], "Five-hour orange used quota comes above weekly green used quota")
        return positions
    }

    func testQuotaStaysInItsOwnSlotAtBothPlayerHeightsOnBothDisplayTypes() throws {
        for inset in [0, 33] {
            for height in [175, 215] {
                let solo = try bitmap(quota: quota, device: nil, height: height, topSafeInset: inset)
                let both = try bitmap(quota: quota, device: device, height: height, topSafeInset: inset)
                XCTAssertEqual(both.pixelsWide, width)
                XCTAssertEqual(both.pixelsHigh, height)
                let soloTracks = try assertQuotaTracks(in: solo, allowHeadphoneDivider: false)
                let pairedTracks = try assertQuotaTracks(in: both, allowHeadphoneDivider: true)
                XCTAssertEqual(soloTracks, pairedTracks)

                let quotaInk = try whiteInk(in: solo, rows: 0..<height, threshold: 0.35)
                XCTAssertGreaterThan(quotaInk.y.lowerBound, inset + 30)
                XCTAssertLessThan(quotaInk.y.upperBound, height - 3)
            }
        }
    }

    func testMonitorUsesThePlayersFullHeightWithVolumeAndLyrics() async throws {
        let suite = "valora.monitor-volume-layout.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["enableCodexUsage": true, "showLyrics": true], forKey: "referenceSettingsUI")
        let model = AppModel(settings: RevivalSettings(defaults: defaults))
        model.notchGeometry = .calculate(screenWidth: 1920, safeAreaTop: 0, auxiliaryLeftWidth: nil,
                                         auxiliaryRightWidth: nil, menuBarHeight: 30, simulated: true)
        model.settings.forceSimulatedNotch = true
        model.settings.nowPlayingEnabled = true
        model.settings.bluetoothEnabled = true
        model.title = "Fixture"
        model.playing = true
        model.presenter.mediaStateChanged()
        model.devices = [device]
        let sample = quota
        let reading = CodexRateLimits(fiveHour: sample.fiveHour, week: sample.week,
                                      resetAvailableCount: sample.resetAvailableCount,
                                      resetCredits: sample.resetCredits, observedAt: Date())
        let provider = CodexUsageProvider(readLimits: { reading })
        model.codexUsage = provider
        provider.start()
        defer { provider.stop() }
        let deadline = ContinuousClock.now + .seconds(2)
        while provider.isRefreshing && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertNotNil(model.expandedQuotaSnapshot)
        let generation = try XCTUnwrap(model.presentation.begin(expanding: true))
        model.presentation.complete(generation: generation)
        for lyrics in [false, true] {
            model.lyrics = lyrics
                ? LyricsDisplayState(status: .ready, timeline: LyricTimeline(lines: [LyricLine(start: 0, text: "歌词")]))
                : LyricsDisplayState(status: .unavailable)
            for volume in [false, true] {
                model.expandedShowsMonitor = false
                model.showsOutputVolume = volume
                let playerSize = model.visibleSize
                let height = 175 + (lyrics ? 40 : 0) + (volume ? 32 : 0)
                XCTAssertEqual(playerSize.height, CGFloat(height))
                model.presenter.openExpandedMonitor()
                XCTAssertTrue(model.expandedShowsMonitor)
                XCTAssertEqual(model.visibleSize, playerSize)
                let view = NotchView(model: model, settings: model.settings)
                    .frame(width: playerSize.width, height: playerSize.height)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let actual = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                let expected = try bitmap(quota: sample, device: device, height: height)
                let actualRows = try assertQuotaTracks(in: actual, allowHeadphoneDivider: true)
                let expectedRows = try assertQuotaTracks(in: expected, allowHeadphoneDivider: true)
                XCTAssertEqual(actualRows, expectedRows, "Quota bars must use the full \(height) pt inside the outline")
            }
        }
    }

    private func whiteInk(in image: NSBitmapImageRep, rows: Range<Int>, threshold: CGFloat = 0.65) throws
        -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        var minX = image.pixelsWide, maxX = -1
        var occupied: [Int] = []
        for y in rows {
            let row = (0..<image.pixelsWide).filter { x in
                let sample = color(in: image, x: x, y: y)
                return min(sample.redComponent, sample.greenComponent, sample.blueComponent) > threshold
            }
            if let first = row.first, let last = row.last {
                minX = min(minX, first)
                maxX = max(maxX, last)
                occupied.append(y)
            }
        }
        let vertical = try span(occupied)
        return (minX...maxX, vertical)
    }

    func testCreditFooterHasCountAtLeftAndOnlyUpcomingExpiryAtRight() throws {
        var snapshot = quota
        let dated = try bitmap(quota: snapshot, device: nil, height: 175)
        let weeklyBar = try XCTUnwrap(trackRows(in: dated).last)
        let footer = (weeklyBar + 4)..<dated.pixelsHigh
        let withDate = try whiteInk(in: dated, rows: footer, threshold: 0.35)
        XCTAssertEqual(withDate.x.lowerBound, 47, accuracy: 3)
        XCTAssertEqual(withDate.x.upperBound, 298, accuracy: 3)

        snapshot.resetCredits = []
        let undated = try bitmap(quota: snapshot, device: nil, height: 175)
        let countOnly = try whiteInk(in: undated, rows: footer, threshold: 0.35)
        XCTAssertEqual(countOnly.x.lowerBound, withDate.x.lowerBound, accuracy: 1)
        XCTAssertLessThan(countOnly.x.upperBound, width / 2)
    }

    func testHeadphonesKeepTopSlotAndClearHardwareWhenQuotaIsMissing() throws {
        for inset in [0, 33] {
            for height in [175, 215] {
                let paired = try bitmap(quota: quota, device: device, height: height, topSafeInset: inset)
                let solo = try bitmap(quota: .initial, device: device, height: height, topSafeInset: inset)
                let top = try whiteInk(in: paired, rows: 0..<(inset + 30))
                let only = try whiteInk(in: solo, rows: 0..<height)
                XCTAssertEqual(top.x.lowerBound, 47, accuracy: 3)
                XCTAssertEqual(top.x.upperBound, 298, accuracy: 3)
                XCTAssertGreaterThanOrEqual(top.y.lowerBound, inset)
                XCTAssertEqual(mid(top.y), inset + 15, accuracy: 3)
                XCTAssertEqual(only.x, top.x)
                XCTAssertEqual(only.y, top.y)
                XCTAssertTrue(try trackRows(in: solo).isEmpty)
            }
        }
    }

    func testQuotaGapsShareAvailableHeightAndKeepFooterClear() throws {
        for inset in [0, 33] {
            for height in [175, 207, 215, 247] {
                let image = try bitmap(quota: quota, device: device, height: height, topSafeInset: inset)
                let contentTop = inset + 30
                let tracks = try assertQuotaTracks(in: image, allowHeadphoneDivider: true)
                XCTAssertEqual(tracks.count, 2)
                // Read the leading label ink, away from symbols, accents and dates.
                var bands: [ClosedRange<Int>] = []
                for y in contentTop..<height {
                    let text = (47..<100).contains { x in
                        let c = color(in: image, x: x, y: y)
                        return min(c.redComponent, c.greenComponent, c.blueComponent) > 0.5
                    }
                    guard text else { continue }
                    if let last = bands.last, last.upperBound + 1 == y {
                        bands[bands.count - 1] = last.lowerBound...y
                    } else {
                        bands.append(y...y)
                    }
                }
                guard bands.count == 4, tracks.count == 2 else {
                    XCTFail("Expected title, five-hour, weekly and credit labels: \(bands)")
                    continue
                }
                let firstGap = bands[0].lowerBound - contentTop
                let groupGaps = [bands[1].lowerBound - bands[0].upperBound - 1,
                                 bands[2].lowerBound - tracks[0] - 2,
                                 bands[3].lowerBound - tracks[1] - 2]
                let bottom = height - bands[3].upperBound - 1
                print("MONITOR_GAPS height=\(height) inset=\(inset) divider=\(firstGap) groups=\(groupGaps) bottom=\(bottom)")
                XCTAssertLessThanOrEqual(firstGap, 21)
                XCTAssertGreaterThanOrEqual(bottom, 11)
                let spread = try XCTUnwrap(groupGaps.max()) - XCTUnwrap(groupGaps.min())
                XCTAssertLessThanOrEqual(spread, 3)
            }
        }
    }

    /// Optional native comparison image for design review. All four panels use synthetic readings.
    func testRenderSpacingComparison() throws {
        func panel(_ height: CGFloat, physical: Bool) -> some View {
            let geometry = NotchGeometry.calculate(screenWidth: 1728, safeAreaTop: physical ? 33 : 0,
                auxiliaryLeftWidth: physical ? 771.5 : nil, auxiliaryRightWidth: physical ? 771.5 : nil,
                menuBarHeight: 31, simulated: !physical)
            let contour = NotchContour.stationary(geometry: geometry, simulated: !physical, expanded: true,
                expandedCorners: true, active: false, visibleHeight: height)
            let shape = NotchShape(topRadius: contour.topRadius, bottomRadius: contour.bottomRadius, style: contour.style)
            return IdleNotchMonitorView(quota: quota, device: device, topSafeInset: physical ? 33 : 0)
                .frame(width: CGFloat(width), height: height)
                .background(shape.fill(.black))
                .frame(width: 375, height: height + 6, alignment: .top)
        }
        let comparison = Grid(horizontalSpacing: 12, verticalSpacing: 8) {
            ForEach([false, true], id: \.self) { physical in
                let display = physical ? "物理刘海" : "非物理刘海"
                GridRow {
                    Text("\(display) · 无歌词")
                    Text("\(display) · 有歌词")
                }
                GridRow(alignment: .top) {
                    panel(175, physical: physical)
                    panel(215, physical: physical)
                }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.black)
        .padding(12)
        .background(Color(red: 0.80, green: 0.85, blue: 0.88))
        let renderer = ImageRenderer(content: comparison)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        XCTAssertEqual(bitmap.pixelsWide, 1572)
        XCTAssertGreaterThan(bitmap.pixelsHigh, 2 * (175 + 215))
        guard let file = ProcessInfo.processInfo.environment["VALORA_MONITOR_SPACING_PNG"] else { return }
        let output = URL(fileURLWithPath: file)
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
    }

    func testRenderPairedSampleAtRetinaScale() throws {
        let size = NotchGeometry.calculate(screenWidth: 1920, safeAreaTop: 0,
            auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 31, simulated: true)
        let contour = NotchContour.stationary(geometry: size, simulated: true, expanded: true,
            expandedCorners: true, active: false, visibleHeight: size.expanded.height)
        let shape = NotchShape(topRadius: contour.topRadius, bottomRadius: contour.bottomRadius,
                               style: contour.style)
        let content = IdleNotchMonitorView(quota: quota, device: device)
            .frame(width: size.expanded.width, height: size.expanded.height)
            .background(shape.fill(.black))
            .frame(width: 385, height: 187, alignment: .top)
            .background(Color(red: 0.78, green: 0.83, blue: 0.87))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        XCTAssertEqual(bitmap.pixelsWide, 770)
        XCTAssertEqual(bitmap.pixelsHigh, 374)
        if let output = ProcessInfo.processInfo.environment["VALORA_HOVER_MONITOR_PNG"] {
            let url = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}

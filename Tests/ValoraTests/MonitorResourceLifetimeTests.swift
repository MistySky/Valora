import XCTest
@testable import Valora

@MainActor
final class MonitorResourceLifetimeTests: XCTestCase {
    func testBlockedSampleDoesNotKeepMonitorAliveOrRepopulateCache() async {
        let queue = DispatchQueue(label: "valora.test.monitor.lifetime")
        let reader = GatedReader()
        reader.startGating()
        var monitor: SystemMonitor? = SystemMonitor(reader: reader, sampleQueue: queue)
        weak let owner = monitor
        monitor?.setPanelVisible(true)
        monitor?.start()
        guard reader.waitUntilSampling() else {
            reader.releaseSample()
            return XCTFail("The injected sample did not start")
        }
        monitor = nil
        XCTAssertNil(owner)
        reader.releaseSample()
        queue.sync {}
        let deadline = ContinuousClock.now + .seconds(1)
        while reader.trimCount == 0, .now < deadline { await Task.yield() }
        XCTAssertEqual(reader.trimCount, 1)
        XCTAssertFalse(reader.hasCachedSample)
    }
}

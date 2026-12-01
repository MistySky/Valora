import AppKit
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class LauncherAppDetailsTests: XCTestCase {
    func testReadsSelectedBundleMetadataAndRejectsDirectorySize() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = LauncherApplication(id: "example.fixture", name: "Fixture", url: root.appendingPathComponent("Fixture.app"))
        let contents = app.url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let info = ["CFBundleIdentifier": app.id, "CFBundlePackageType": "APPL",
                    "CFBundleShortVersionString": "2.4", "CFBundleVersion": "78"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let metadata = await LauncherAppMetadata.read(app)
        XCTAssertEqual(metadata.version, "2.4")
        XCTAssertNotNil(metadata.created)
        XCTAssertNil(metadata.byteCount)
        XCTAssertNil(LauncherAppMetadata.packageBytes(indexed: 96, directory: 96, executable: 28))
        XCTAssertNil(LauncherAppMetadata.packageBytes(indexed: 4096, directory: 96, executable: 32000))
        XCTAssertEqual(LauncherAppMetadata.packageBytes(indexed: 45000, directory: 96, executable: 32000), 45000)
    }

    func testLateMetadataCannotReplaceNewSelectionOrRestoreClearedDetails() async throws {
        _ = NSApplication.shared
        let first = LauncherApplication(id: "one", name: "One", url: URL(fileURLWithPath: "/one.app"))
        let second = LauncherApplication(id: "two", name: "Two", url: URL(fileURLWithPath: "/two.app"))
        let (requests, signal) = AsyncStream<CheckedContinuation<LauncherAppMetadata, Never>>.makeStream()
        defer { signal.finish() }
        let details = LauncherAppDetails { app in
            if app == first {
                return await withCheckedContinuation { signal.yield($0) }
            }
            return LauncherAppMetadata(version: "2")
        }
        let host = try XCTUnwrap(details.subviews.first as? NSHostingView<LauncherAppDetailsContent>)
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        var iterator = requests.makeAsyncIterator()
        for replacement in [second, nil] {
            details.select(first, icon: icon)
            let slow = try XCTUnwrap(details.loading)
            guard let pending = await iterator.next() else { return XCTFail("Missing metadata read") }
            if let replacement {
                details.select(replacement, icon: icon)
                await details.loading?.value
                details.select(replacement, icon: icon)
                XCTAssertNil(details.loading)
            } else {
                details.clear()
            }
            pending.resume(returning: LauncherAppMetadata(version: "stale"))
            await slow.value
            XCTAssertEqual(host.rootView.app, replacement)
            XCTAssertEqual(host.rootView.metadata?.version, replacement == nil ? nil : "2")
        }
    }
}

import AppKit
import XCTest
@testable import Valora

@MainActor
final class LauncherResultLimitTests: XCTestCase {
    func testPreviouslySavedWindowModeAndLimitDoNotChangeTheFullTwentyRowPanel() async throws {
        _ = NSApplication.shared
        let suite = "ValoraTests.LauncherLegacySettings.\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        for number in 1...21 {
            let name = "Legacy \(number)"
            let contents = root.appendingPathComponent("\(name).app/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundlePackageType": "APPL", "CFBundleName": name, "CFBundleIdentifier": "test.legacy.\(number)"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }

        for (mode, limit) in [("compact", 1), ("full", 100)] {
            store.set(mode, forKey: "launcherWindowMode")
            store.set(limit, forKey: "launcherResultLimit")
            let catalog = LauncherCatalog(defaults: store, roots: [root])
            await catalog.refresh()
            var presented: NSPanel?
            let controller = ApplicationLauncherController(catalog: catalog, presentPanel: { presented = $0 },
                                                          enabledActions: { _ in [.open] }, performAction: { _, _ in })
            controller.toggle()
            defer { controller.dismiss() }
            let panel = try XCTUnwrap(presented)
            let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first)
            let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first)
            let table = try XCTUnwrap(scroll.documentView as? NSTableView)
            XCTAssertGreaterThan(panel.frame.height, 56)
            XCTAssertFalse(scroll.isHidden)
            XCTAssertEqual(table.numberOfRows, 20)
            view.input.stringValue = "legacy"
            view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.input))
            XCTAssertEqual(table.numberOfRows, 20)
            XCTAssertEqual(catalog.installedApplications().count, 21)
        }
    }
}

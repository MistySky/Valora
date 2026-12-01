import AppKit
import XCTest
@testable import Valora

@MainActor
final class LauncherWindowDragTests: XCTestCase {
    private func send(_ type: NSEvent.EventType, at screenPoint: NSPoint, to panel: NSPanel) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: screenPoint),
                                                     modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        panel.sendEvent(event)
    }

    func testDragFromInputWhitespaceMovesWindowAndTypingKeepsItsTopAnchor() async throws {
        _ = NSApplication.shared
        let suite = "Valora.LauncherWindowDrag.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = FileManager.default.temporaryDirectory.appendingPathComponent(suite).appendingPathExtension("app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        let info = ["CFBundleName": "Test", "CFBundlePackageType": "APPL", "CFBundleIdentifier": "test.launcher.drag"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let catalog = LauncherCatalog(defaults: defaults, roots: [app])
        await catalog.refresh()
        var presented: NSPanel?
        let controller = ApplicationLauncherController(catalog: catalog, presentPanel: { presented = $0 },
                                                       enabledActions: { _ in [] }, performAction: { _, _ in })
        controller.toggle()
        defer { controller.dismiss() }
        let panel = try XCTUnwrap(presented)
        let content = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first)
        let area = try XCTUnwrap(panel.screen?.visibleFrame)
        panel.contentView?.layoutSubtreeIfNeeded()
        let original = panel.frame

        func fieldPoint(at fraction: CGFloat) -> NSPoint {
            let point = NSPoint(x: content.input.bounds.width * fraction, y: content.input.bounds.midY)
            return panel.convertPoint(toScreen: content.input.convert(point, to: nil))
        }
        let start = fieldPoint(at: 0.6)
        let middle = NSPoint(x: start.x + 23, y: start.y + 6)
        let end = NSPoint(x: start.x + 47, y: start.y + 13)
        try send(.leftMouseDown, at: start, to: panel)
        try send(.leftMouseDragged, at: middle, to: panel)
        XCTAssertEqual(panel.frame.minX - original.minX, 23, accuracy: 1)
        try send(.leftMouseDragged, at: end, to: panel)
        try send(.leftMouseUp, at: end, to: panel)
        XCTAssertEqual(panel.frame.minX - original.minX, 47, accuracy: 1)
        XCTAssertEqual(panel.frame.minY - original.minY, 13, accuracy: 1)
        let anchor = NSPoint(x: panel.frame.midX, y: panel.frame.maxY)

        let editor = try XCTUnwrap(content.input.currentEditor() as? NSTextView)
        editor.insertText("Test", replacementRange: editor.selectedRange())
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(content.input.stringValue, "Test")
        XCTAssertEqual(panel.frame, TinycastPalettePlacement.frame(size: panel.frame.size, under: anchor, in: area))
        XCTAssertEqual(panel.frame.size, original.size)

        let glyphs = editor.firstRect(forCharacterRange: NSRange(location: 0, length: 4), actualRange: nil)
        XCTAssertGreaterThan(glyphs.width, 1)
        let textPoint = NSPoint(x: glyphs.midX, y: glyphs.midY)
        XCTAssertNil(content.clickForPossibleWindowDrag(at: panel.convertPoint(fromScreen: textPoint)))
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        let blank = fieldPoint(at: 0.7)
        let beforeClick = panel.frame
        try send(.leftMouseDown, at: blank, to: panel)
        try send(.leftMouseDragged, at: NSPoint(x: blank.x + 1, y: blank.y), to: panel)
        try send(.leftMouseUp, at: blank, to: panel)
        XCTAssertEqual(panel.frame, beforeClick)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 4, length: 0))

        let relocated = NSPoint(x: blank.x - 29, y: blank.y + 4)
        try send(.leftMouseDown, at: blank, to: panel)
        try send(.leftMouseDragged, at: relocated, to: panel)
        try send(.leftMouseUp, at: relocated, to: panel)
        XCTAssertEqual(panel.frame.minX - beforeClick.minX, -29, accuracy: 1)
        let scroll = try XCTUnwrap(content.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        XCTAssertEqual(table.numberOfRows, 1)
        let row = table.convert(table.rect(ofRow: 0), to: nil)
        XCTAssertNil(content.clickForPossibleWindowDrag(at: NSPoint(x: row.midX, y: row.midY)))
        let belowResults = panel.convertPoint(toScreen: NSPoint(x: row.midX, y: row.minY - 35))
        let newPoint = NSPoint(x: belowResults.x + 21, y: belowResults.y + 5)
        let beforeListDrag = panel.frame
        try send(.leftMouseDown, at: belowResults, to: panel)
        try send(.leftMouseDragged, at: newPoint, to: panel)
        try send(.leftMouseUp, at: newPoint, to: panel)
        XCTAssertEqual(panel.frame.minX - beforeListDrag.minX, 21, accuracy: 1)
        for blocked in content.subviews.filter({ $0 is LauncherAppDetails || $0 is LauncherActionBar }) {
            let center = blocked.convert(NSPoint(x: blocked.bounds.midX, y: blocked.bounds.midY), to: nil)
            XCTAssertNil(content.clickForPossibleWindowDrag(at: center))
        }
        editor.insertText("Unmatched", replacementRange: NSRange(location: 0, length: 4))
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.numberOfRows, 0)
        let blankResult = panel.convertPoint(toScreen: NSPoint(x: 160, y: panel.frame.height / 2))
        let moved = NSPoint(x: blankResult.x - 14, y: blankResult.y - 9)
        let beforeEmptyDrag = panel.frame
        try send(.leftMouseDown, at: blankResult, to: panel)
        try send(.leftMouseDragged, at: moved, to: panel)
        try send(.leftMouseUp, at: moved, to: panel)
        XCTAssertEqual(panel.frame.minY - beforeEmptyDrag.minY, -9, accuracy: 1)
        let secondAnchor = NSPoint(x: panel.frame.midX, y: panel.frame.maxY)
        editor.insertText("", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        XCTAssertEqual(content.input.stringValue, "")
        XCTAssertEqual(panel.frame, TinycastPalettePlacement.frame(size: original.size, under: secondAnchor, in: area))
    }
}

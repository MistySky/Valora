import AppKit
import XCTest
@testable import Valora

@MainActor
final class LauncherPinnedInputTests: XCTestCase {
    private final class RecordingEditor: NSTextView {
        var blinkRestarts = 0

        override func updateInsertionPointStateAndRestartTimer(_ restart: Bool) {
            if restart { blinkRestarts += 1 }
            super.updateInsertionPointStateAndRestartTimer(restart)
        }
    }

    private final class RecordingCell: NSTextFieldCell {
        let editor = RecordingEditor()

        override func fieldEditor(for controlView: NSView) -> NSTextView? {
            editor.isFieldEditor = true
            return editor
        }
    }

    func testPinRestartsTheExistingEditorsCaretAndKeepsASelection() async throws {
        _ = NSApplication.shared
        let suite = "Valora.PinCaret."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = LauncherCatalog(defaults: defaults, roots: [], settingsRoots: [])
        let cell = RecordingCell(textCell: "")
        cell.isEditable = true
        var presented: NSPanel?
        let controller = ApplicationLauncherController(catalog: catalog, presentPanel: { panel in
            panel.alphaValue = 0
            let content = panel.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first
            content?.input.cell = cell
            panel.makeKeyAndOrderFront(nil)
            presented = panel
        }, enabledActions: { _ in [] }, performAction: { _, _ in })
        controller.toggle()
        defer { controller.dismiss() }
        let panel = try XCTUnwrap(presented)
        let content = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first)
        let pin = try XCTUnwrap(content.subviews.compactMap { $0 as? NSStackView }.first?
            .arrangedSubviews.compactMap { $0 as? LauncherPinButton }.first)
        let editor = cell.editor
        XCTAssertTrue(panel.firstResponder === editor)
        let beforePin = editor.blinkRestarts
        pin.performClick(nil)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(content.isPinned)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertGreaterThan(editor.blinkRestarts, beforePin)
        XCTAssertTrue(editor.shouldDrawInsertionPoint)
        editor.insertText("query", replacementRange: NSRange(location: 0, length: 0))
        let selection = NSRange(location: 1, length: 3)
        editor.setSelectedRange(selection)
        pin.performClick(nil)
        XCTAssertEqual(editor.selectedRange(), selection)
    }

    private func type(_ letter: String, code: UInt16, in panel: NSPanel) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: panel.windowNumber, context: nil,
                                                   characters: letter, charactersIgnoringModifiers: letter,
                                                   isARepeat: false, keyCode: code))
        NSApp.sendEvent(event)
    }

    func testPinnedSearchReceivesKeyEventsAfterPinClickAndAfterReturning() throws {
        _ = NSApplication.shared
        let suite = "Valora.LauncherPinnedInput.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = LauncherCatalog(defaults: defaults, roots: [])
        var presented: NSPanel?
        let controller = ApplicationLauncherController(catalog: catalog, presentPanel: { panel in
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            presented = panel
        }, enabledActions: { _ in [] }, performAction: { _, _ in })
        controller.toggle()
        defer { controller.dismiss() }
        let panel = try XCTUnwrap(presented)
        let content = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first)
        panel.contentView?.layoutSubtreeIfNeeded()
        let pin = try XCTUnwrap(content.subviews.compactMap { $0 as? NSStackView }.first?
            .arrangedSubviews.compactMap { $0 as? LauncherPinButton }.first)
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertTrue(panel.makeFirstResponder(nil))
        // A key window can have no field editor, e.g. on returning from an AppKit control.
        pin.performClick(nil)
        XCTAssertTrue(content.isPinned)
        try type("a", code: 0, in: panel)
        XCTAssertEqual(content.input.stringValue, "a")

        XCTAssertTrue(panel.makeFirstResponder(nil))
        controller.toggle()
        guard panel.isVisible else { return XCTFail("The pinned window should resume input") }
        XCTAssertTrue(panel.isKeyWindow)
        try type("s", code: 1, in: panel)
        XCTAssertEqual(content.input.stringValue, "as")

        let other = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: true)
        other.alphaValue = 0
        other.isReleasedWhenClosed = false
        defer { other.close() }
        other.makeKeyAndOrderFront(nil)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(panel.isVisible)
        let field = content.input
        let point = field.convert(NSPoint(x: field.bounds.width - 8, y: field.bounds.midY), to: nil)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: panel.windowNumber, context: nil,
                                                         eventNumber: 0, clickCount: 1, pressure: 0))
            NSApp.sendEvent(click)
        }
        XCTAssertTrue(panel.isKeyWindow)
        try type("d", code: 2, in: panel)
        XCTAssertEqual(field.stringValue, "asd")
        other.makeKeyAndOrderFront(nil)
        controller.toggle()
        XCTAssertTrue(panel.isKeyWindow)
        try type("f", code: 3, in: panel)
        XCTAssertEqual(field.stringValue, "asdf")

        let app = LauncherApplication(id: "test.target", name: "Target", url: URL(filePath: "/tmp/Target.app"))
        content.onAction?(.open, app)
        XCTAssertTrue(content.isPinned)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        controller.toggle()
        XCTAssertTrue(panel.isKeyWindow)
        try type("g", code: 5, in: panel)
        XCTAssertEqual(field.stringValue, "asdfg")

        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 5, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        let mark = editor.markedRange()
        pin.performClick(nil)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertEqual(editor.markedRange(), mark)
        editor.unmarkText()
    }
}

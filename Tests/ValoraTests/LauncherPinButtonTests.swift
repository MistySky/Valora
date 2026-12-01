import AppKit
import XCTest
@testable import Valora

@MainActor
final class LauncherPinButtonTests: XCTestCase {
    func testMouseClicksAcrossThePinTargetToggleOnceAndDraggingOutCancels() throws {
        _ = NSApplication.shared
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        let panel = NSPanel(contentRect: container.bounds, styleMask: [.titled, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.contentView = container
        let input = NSTextField(frame: NSRect(x: 8, y: 14, width: 140, height: 24))
        let pin = LauncherPinButton(frame: NSRect(x: 200, y: 6, width: 44, height: 44))
        container.addSubview(input)
        container.addSubview(pin)
        panel.orderFront(nil)
        defer { panel.close() }
        XCTAssertTrue(panel.makeFirstResponder(input))
        let editor = try XCTUnwrap(input.currentEditor())
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.isKeyWindow)
        var toggles: [Bool] = []
        pin.onChange = { toggles.append($0) }

        func click(from down: NSPoint, to up: NSPoint, count: Int = 1) throws {
            func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: pin.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseUp ? 0 : 1))
            }
            // Native button tracking can consume the following events inside mouseDown.
            NSApp.postEvent(try event(.leftMouseUp, at: up), atStart: true)
            if down != up { NSApp.postEvent(try event(.leftMouseDragged, at: up), atStart: true) }
            panel.sendEvent(try event(.leftMouseDown, at: down))
            let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
            while let next = NSApp.nextEvent(matching: mask, until: Date(), inMode: .default, dequeue: false),
                  next.window === panel,
                  let remaining = NSApp.nextEvent(matching: mask, until: Date(), inMode: .default, dequeue: true) {
                panel.sendEvent(remaining)
            }
        }

        let edgePoints = [NSPoint(x: 1, y: 1), NSPoint(x: 43, y: 1),
                          NSPoint(x: 1, y: 43), NSPoint(x: 43, y: 43)]
        for (index, point) in edgePoints.enumerated() {
            try click(from: point, to: point)
            XCTAssertEqual(toggles.count, index + 1, "Click at \(point) must fire exactly once")
            XCTAssertEqual(pin.isPinned, index.isMultiple(of: 2))
        }
        let center = NSPoint(x: pin.bounds.midX, y: pin.bounds.midY)
        try click(from: center, to: center)
        try click(from: center, to: center, count: 2)
        try click(from: center, to: NSPoint(x: pin.bounds.maxX + 5, y: center.y))
        XCTAssertEqual(toggles, [true, false, true, false, true, false])
        XCTAssertFalse(pin.isPinned)
        XCTAssertTrue(panel.firstResponder === editor)
    }

    func testRestoringAndTogglingThePinPreservesTheSearchFieldFocus() throws {
        _ = NSApplication.shared
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 56))
        let window = NSWindow(contentRect: container.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = container
        let input = NSTextField(frame: NSRect(x: 12, y: 12, width: 150, height: 24))
        let pin = LauncherPinButton(frame: NSRect(x: 196, y: 14, width: 28, height: 28))
        container.addSubview(input)
        container.addSubview(pin)
        XCTAssertTrue(window.makeFirstResponder(input))
        let editor = try XCTUnwrap(window.firstResponder)
        let glyph = try XCTUnwrap(pin.subviews.compactMap { $0 as? NSImageView }.first)
        var changes: [Bool] = []
        pin.onChange = { changes.append($0) }
        XCTAssertFalse(pin.isPinned)
        XCTAssertTrue(pin.refusesFirstResponder)
        XCTAssertEqual(pin.accessibilityRole(), .checkBox)
        XCTAssertEqual(pin.accessibilityLabel(), "固定启动台")
        XCTAssertEqual(pin.accessibilityValue() as? NSNumber, false)
        XCTAssertEqual(pin.toolTip, "固定启动台")
        XCTAssertEqual(glyph.contentTintColor, NSColor.secondaryLabelColor)
        XCTAssertNotNil(glyph.image)

        pin.isPinned = true
        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(pin.toolTip, "取消固定启动台")
        XCTAssertEqual(pin.accessibilityValue() as? NSNumber, true)
        XCTAssertEqual(glyph.contentTintColor, LauncherPanelSurface.accentColor)
        XCTAssertNotNil(glyph.image)
        pin.layoutSubtreeIfNeeded()
        let center = NSPoint(x: pin.frame.midX, y: pin.frame.midY)
        XCTAssertTrue(pin.hitTest(center) === pin)
        pin.performClick(nil)
        XCTAssertFalse(pin.isPinned)
        XCTAssertEqual(pin.toolTip, "固定启动台")
        pin.performClick(nil)
        XCTAssertTrue(pin.isPinned)
        XCTAssertEqual(changes, [false, true])
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertFalse(window.isVisible)
    }
}

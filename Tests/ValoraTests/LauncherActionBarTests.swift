import AppKit
import XCTest
@testable import Valora

@MainActor
final class LauncherActionBarTests: XCTestCase {
    private let titles = ["打开", "在访达中显示", "编辑别名", "退出应用", "重启应用", "显示简介"]

    private func buttons(in bar: LauncherActionBar) -> [NSButton] {
        bar.layoutSubtreeIfNeeded()
        return bar.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
    }

    private func choose(_ item: NSMenuItem) throws {
        let selector = try XCTUnwrap(item.action)
        XCTAssertTrue(NSApp.sendAction(selector, to: item.target, from: item))
    }

    func testActionGlyphsUseCachedNativeImagesAndTwoBlueTonesForOpen() throws {
        _ = NSApplication.shared
        for item in LauncherBarItem.main {
            let enabled = try XCTUnwrap(LauncherActionBarGlyphs.image(for: item, enabled: true))
            XCTAssertEqual(enabled.size, NSSize(width: 28, height: 28))
            XCTAssertTrue(enabled === LauncherActionBarGlyphs.image(for: item, enabled: true))
            XCTAssertEqual(enabled.isTemplate, item != .action(.open))
            let disabled = try XCTUnwrap(LauncherActionBarGlyphs.image(for: item, enabled: false))
            XCTAssertTrue(disabled.isTemplate)
        }

        let open = try XCTUnwrap(LauncherActionBarGlyphs.image(for: .action(.open), enabled: true))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 28, height: 28, bitsPerComponent: 8, bytesPerRow: 112,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
        open.draw(in: NSRect(origin: .zero, size: open.size))
        NSGraphicsContext.restoreGraphicsState()
        let pixels = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self)
        func rgb(x: Int, y: Int) -> [UInt8] {
            let offset = y * canvas.bytesPerRow + x * 4
            return [pixels[offset], pixels[offset + 1], pixels[offset + 2]]
        }
        XCTAssertEqual(rgb(x: 8, y: 8), [34, 112, 245])
        XCTAssertEqual(rgb(x: 19, y: 8), [150, 195, 255])
    }

    func testActionsFollowAvailabilityAndKeepTheSearchFieldFocused() throws {
        _ = NSApplication.shared
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 120))
        let window = NSWindow(contentRect: container.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = container
        let input = NSTextField(frame: NSRect(x: 10, y: 70, width: 240, height: 24))
        let bar = LauncherActionBar(frame: NSRect(x: 8, y: 8, width: 784, height: 46))
        container.addSubview(input)
        container.addSubview(bar)
        XCTAssertTrue(window.makeFirstResponder(input))
        let editor = try XCTUnwrap(window.firstResponder)
        let visible = buttons(in: bar)
        let glass = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        XCTAssertEqual(glass.frame, bar.bounds)
        XCTAssertEqual(glass.style, .clear)
        XCTAssertEqual(glass.cornerRadius, 14)
        XCTAssertEqual(visible.compactMap { $0.accessibilityLabel() }, titles)
        let open = try XCTUnwrap(visible.first)
        let contents = try XCTUnwrap(open.subviews.compactMap { $0 as? NSStackView }.first)
        let icon = try XCTUnwrap(contents.arrangedSubviews.compactMap { $0 as? NSImageView }.first)
        var actions: [LauncherAction] = []
        bar.onAction = { actions.append($0) }

        for button in visible {
            XCTAssertTrue(button.refusesFirstResponder)
            XCTAssertFalse(button.isEnabled)
            XCTAssertEqual(button.keyEquivalent, "")
            XCTAssertTrue(button.subviews.compactMap { $0 as? NSTextField }.isEmpty)
            let group = try XCTUnwrap(button.subviews.compactMap { $0 as? NSStackView }.first)
            XCTAssertEqual(group.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }, [try XCTUnwrap(button.accessibilityLabel())])
            let symbol = try XCTUnwrap(group.arrangedSubviews.compactMap { $0 as? NSImageView }.first)
            XCTAssertNotNil(symbol.image)
            button.performClick(nil)
        }
        XCTAssertEqual(open.toolTip, "打开")
        XCTAssertEqual(visible.first(where: { $0.accessibilityLabel() == "编辑别名" })?.toolTip, "编辑别名")
        XCTAssertTrue(actions.isEmpty)
        XCTAssertEqual(icon.contentTintColor, NSColor.disabledControlTextColor)
        bar.setEnabledActions([.open, .revealInFinder, .editAlias, .showInfo])
        XCTAssertNil(icon.contentTintColor)
        XCTAssertFalse(try XCTUnwrap(icon.image).isTemplate)
        let caption = try XCTUnwrap(contents.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(caption.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                       LauncherPanelSurface.accentColor)
        XCTAssertEqual(visible.map(\.isEnabled), [true, true, true, false, false, true])
        for button in visible { button.performClick(nil) }
        XCTAssertEqual(actions, [.open, .revealInFinder, .editAlias, .showInfo])
        XCTAssertTrue(window.firstResponder === editor)
        bar.setEnabledActions([])
        XCTAssertFalse(visible.contains(where: \.isEnabled))
        XCTAssertFalse(window.isVisible)

        for size in [NSSize(width: 280, height: 36), NSSize(width: 640, height: 46), NSSize(width: 734, height: 50)] {
            bar.setFrameSize(size)
            let visible = buttons(in: bar)
            if size.width >= 640 { XCTAssertEqual(visible.compactMap { $0.accessibilityLabel() }, titles) }
            XCTAssertEqual(visible.first?.frame.minX, 0)
            XCTAssertEqual(visible.last?.frame.maxX, size.width)
            for (left, right) in zip(visible, visible.dropFirst()) {
                XCTAssertEqual(left.frame.maxX, right.frame.minX)
                XCTAssertEqual(left.frame.width, right.frame.width, accuracy: 1)
            }
            for button in visible {
                let group = try XCTUnwrap(button.subviews.compactMap { $0 as? NSStackView }.first)
                XCTAssertEqual(button.frame.height, size.height)
                XCTAssertEqual(group.frame.midX, button.bounds.midX, accuracy: 0.5)
                XCTAssertEqual(group.frame.midY, button.bounds.midY, accuracy: 0.5)
                XCTAssertTrue(button.bounds.contains(group.frame))
                let point = button.convert(NSPoint(x: group.frame.midX, y: group.frame.midY), to: bar)
                XCTAssertTrue(button.hitTest(point) === button)
            }
        }
    }

    func testOverflowRetainsTheOriginalSelectionAndAvailability() throws {
        _ = NSApplication.shared
        let bar = LauncherActionBar(frame: NSRect(x: 0, y: 0, width: 120, height: 46))
        var first: [LauncherAction] = []
        var second: [LauncherAction] = []
        bar.onAction = { first.append($0) }
        bar.setEnabledActions([.quit])
        let small = buttons(in: bar)
        XCTAssertEqual(small.compactMap { $0.accessibilityLabel() }, ["更多"])
        let moreButton = try XCTUnwrap(small.first)
        XCTAssertTrue(moreButton.isEnabled)
        let menu = try XCTUnwrap(bar.actionMenu(for: moreButton))
        XCTAssertEqual(menu.items.map(\.title), titles)
        XCTAssertEqual(menu.items.filter(\.isEnabled).map(\.title), ["退出应用"])
        XCTAssertTrue(menu.items.allSatisfy { $0.submenu == nil })
        bar.onAction = { second.append($0) }
        bar.setEnabledActions([.restart])
        try choose(XCTUnwrap(menu.item(withTitle: "退出应用")))
        try choose(XCTUnwrap(menu.item(withTitle: "重启应用")))
        XCTAssertEqual(first, [.quit])
        XCTAssertTrue(second.isEmpty)

        let updated = try XCTUnwrap(bar.actionMenu(for: moreButton))
        XCTAssertEqual(updated.items.filter(\.isEnabled).map(\.title), ["重启应用"])
        try choose(XCTUnwrap(updated.item(withTitle: "重启应用")))
        XCTAssertEqual(second, [.restart])

        bar.setFrameSize(NSSize(width: 280, height: 36))
        XCTAssertEqual(buttons(in: bar).compactMap { $0.accessibilityLabel() }, ["打开", "在访达中显示", "更多"])
        let partial = try XCTUnwrap(bar.actionMenu(for: moreButton))
        XCTAssertEqual(partial.items.map(\.title), Array(titles.dropFirst(2)))
        bar.setEnabledActions([.open])
        XCTAssertFalse(moreButton.isEnabled)
        XCTAssertFalse(bar.isTrackingMenu)
    }
}

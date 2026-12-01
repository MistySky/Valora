import AppKit
import SwiftUI
import XCTest
@testable import Valora

@MainActor
final class LauncherPanelTests: XCTestCase {
    private let enter = #selector(NSResponder.insertNewline(_:))
    private let escape = #selector(NSResponder.cancelOperation(_:))
    private let down = #selector(NSResponder.moveDown(_:))
    private let up = #selector(NSResponder.moveUp(_:))

    private func withContent(names: [String] = ["Panel One", "Panel Two"],
                             _ check: @MainActor (LauncherPanelContent, LauncherCatalog) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = "Valora.LauncherPanelTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        for name in names {
            let contents = root.appendingPathComponent("\(name).app/Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundleName": name, "CFBundlePackageType": "APPL",
                        "CFBundleIdentifier": "example.\(name.replacingOccurrences(of: " ", with: ""))"]
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        let catalog = LauncherCatalog(defaults: defaults, roots: [root], readLastUsed: { _ in nil })
        await catalog.refresh()
        let view = LauncherPanelContent(catalog: catalog,
                                        enabledActions: { _ in [.open, .editAlias, .showInfo, .revealInFinder] })
        view.catalogDidRefresh()
        try await check(view, catalog)
    }

    private func type(_ text: String, into view: LauncherPanelContent) {
        view.input.stringValue = text
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.input))
    }

    func testHeaderHasDraggableSpaceBesideEditableTextAndThePin() async throws {
        try await withContent { view, _ in
            let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let midY = view.bounds.maxY - 30
            XCTAssertTrue(view.hitTest(NSPoint(x: 34, y: midY)) === view)
            let dragPoint = NSPoint(x: view.bounds.maxX - 56, y: midY)
            XCTAssertTrue(view.hitTest(dragPoint) === view)
            XCTAssertNotNil(view.clickForPossibleWindowDrag(at: view.convert(dragPoint, to: nil)))
            let inputCenter = view.convert(NSPoint(x: view.input.bounds.midX, y: view.input.bounds.midY), from: view.input)
            let inputHit = try XCTUnwrap(view.hitTest(inputCenter))
            XCTAssertTrue(inputHit === view.input || inputHit.isDescendant(of: view.input))
            let center = NSPoint(x: view.bounds.maxX - 30, y: midY)
            let pin = try XCTUnwrap(view.hitTest(center) as? LauncherPinButton)
            for dx in [-21, 0, 21] {
                for dy in [-21, 0, 21] {
                    let point = NSPoint(x: center.x + CGFloat(dx), y: center.y + CGFloat(dy))
                    XCTAssertTrue(view.hitTest(point) === pin, "\(point)")
                    XCTAssertNil(view.clickForPossibleWindowDrag(at: view.convert(point, to: nil)))
                }
            }
        }
    }

    func testKeyboardCanRevealTheLastResultAboveTheFloatingBar() async throws {
        try await withContent(names: (1...12).map { "Panel \($0)" }) { view, _ in
            let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first)
            let table = try XCTUnwrap(scroll.documentView as? LauncherResultTable)
            let bar = try XCTUnwrap(view.subviews.compactMap { $0 as? LauncherActionBar }.first)
            let underBar = table.convert(NSPoint(x: 40, y: bar.bounds.midY), from: bar)
            XCTAssertGreaterThanOrEqual(table.row(at: underBar), 0)
            XCTAssertNil(table.resultToolTip(at: underBar))
            let field = NSTextView(frame: .zero)
            for _ in 1..<table.numberOfRows {
                XCTAssertTrue(view.control(view.input, textView: field, doCommandBy: down))
            }
            XCTAssertEqual(table.selectedRow, table.numberOfRows - 1)
            let visibleRow = view.convert(table.rect(ofRow: table.selectedRow), from: table)
            XCTAssertGreaterThanOrEqual(visibleRow.minY, bar.frame.maxY)
        }
    }

    func testToolbarMenuKeepsItsApplicationWhileResultsChange() async throws {
        try await withContent { view, _ in
            let bar = try XCTUnwrap(view.subviews.compactMap { $0 as? LauncherActionBar }.first)
            var actions: [LauncherAction] = []
            var targets: [String] = []
            view.onAction = { action, app in
                actions.append(action)
                targets.append(app.name)
            }
            let menuAction = try XCTUnwrap(bar.onAction)
            type("Panel Two", into: view)
            menuAction(.revealInFinder)
            bar.onAction?(.showInfo)
            XCTAssertEqual(actions, [.revealInFinder, .showInfo])
            XCTAssertEqual(targets, ["Panel One", "Panel Two"])
            type("unmatched", into: view)
            XCTAssertNil(bar.onAction)
        }
    }

    func testFinderInfoDismissesEvenPinnedLauncherBeforeRequestingSelectedItem() async throws {
        try await withContent { _, catalog in
            var panels: [NSPanel] = []
            var requests: [String] = []
            var received: XCTestExpectation?
            let controller = ApplicationLauncherController(catalog: catalog, presentPanel: { panels.append($0) },
                                                           enabledActions: { _ in [.showInfo] }) { action, app in
                XCTAssertEqual(action, .showInfo)
                XCTAssertNil(panels.last?.delegate)
                requests.append(app.name)
                received?.fulfill()
            }
            for (name, pinned) in [("Panel One", false), ("Panel Two", true)] {
                let expected = XCTestExpectation(description: name)
                received = expected
                controller.toggle()
                let panel = try XCTUnwrap(panels.last)
                let content = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first)
                type(name, into: content)
                content.isPinned = pinned
                let bar = try XCTUnwrap(content.subviews.compactMap { $0 as? LauncherActionBar }.first)
                bar.onAction?(.showInfo)
                XCTAssertNil(panel.delegate)
                let result = await XCTWaiter.fulfillment(of: [expected], timeout: 2)
                XCTAssertEqual(result, .completed)
            }
            XCTAssertEqual(panels.count, 2)
            XCTAssertEqual(requests, ["Panel One", "Panel Two"])
        }
    }

    func testPinKeepsTheQueryThroughBlurAndLaunchUntilExplicitlyDismissed() async throws {
        try await withContent { _, catalog in
            var presentations: [NSPanel] = []
            var opened: [String] = []
            let started = XCTestExpectation(description: "Application opened")
            let controller = ApplicationLauncherController(catalog: catalog, presentPanel: { presentations.append($0) },
                                                           enabledActions: { _ in [.open] }) { _, app in
                opened.append(app.name)
                started.fulfill()
            }
            defer { controller.dismiss() }
            controller.toggle()
            let panel = try XCTUnwrap(presentations.last)
            let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first)
            view.isPinned = true
            type("Panel Two", into: view)
            let expanded = panel.frame
            let bar = try XCTUnwrap(view.subviews.compactMap { $0 as? LauncherActionBar }.first)
            bar.onAction?(.open)
            bar.onAction?(.open)
            controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
            view.onMenuDidClose?()
            let start = await XCTWaiter.fulfillment(of: [started], timeout: 2)
            XCTAssertEqual(start, .completed)
            XCTAssertEqual(opened, ["Panel Two"])
            XCTAssertTrue(panel.delegate === controller)
            XCTAssertEqual(view.input.stringValue, "Panel Two")
            XCTAssertEqual(panel.frame, expanded)
            // The fixture panel is deliberately never key. A second invocation refocuses it.
            let previousPresentationCount = presentations.count
            controller.toggle()
            XCTAssertEqual(presentations.count, previousPresentationCount + 1)
            XCTAssertTrue(presentations.last === panel)
            XCTAssertTrue(panel.delegate === controller)
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: escape))
            XCTAssertNil(panel.delegate)
            controller.toggle()
            let next = try XCTUnwrap(presentations.last)
            let nextView = try XCTUnwrap(next.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first)
            XCTAssertFalse(next === panel)
            XCTAssertFalse(nextView.isPinned)
            nextView.isPinned = true
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            XCTAssertNil(next.delegate)
        }
    }

    func testPanelLimitsRowsAfterRankingTheWholeCatalog() async throws {
        let names = (1...23).map { String(format: "Panel %02d", $0) }
        try await withContent(names: names) { view, catalog in
            let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first)
            let table = try XCTUnwrap(scroll.documentView as? NSTableView)
            XCTAssertEqual(table.numberOfRows, 20)
            let pickerApps = catalog.installedApplications()
            XCTAssertEqual(pickerApps.count, names.count)
            let last = try XCTUnwrap(pickerApps.last)
            catalog.setAlias("panel", for: last)
            type("panel", into: view)
            XCTAssertEqual(table.numberOfRows, 20)
            var selection: LauncherApplication?
            view.onAction = { action, app in
                XCTAssertEqual(action, .open)
                selection = app
            }
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: enter))
            XCTAssertEqual(selection, last)
            XCTAssertEqual(catalog.results(for: "panel").count, names.count)
            type(last.name, into: view)
            XCTAssertEqual(table.numberOfRows, 1)
            type("", into: view)
            XCTAssertEqual(table.numberOfRows, 20)
        }
    }

    func testCompositionSelectionAndReturn() async throws {
        try await withContent { view, _ in
            var launched: [String] = []
            var dismissed = false
            view.onAction = { action, app in
                XCTAssertEqual(action, .open)
                launched.append(app.name)
            }
            view.onDismiss = { dismissed = true }
            type("Panel", into: view)
            let editor = NSTextView(frame: .zero)
            editor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(editor.hasMarkedText())
            for command in [enter, escape, down, up] {
                XCTAssertFalse(view.control(view.input, textView: editor, doCommandBy: command))
            }
            XCTAssertTrue(launched.isEmpty)
            XCTAssertFalse(dismissed)
            editor.unmarkText()
            for command in [down, enter, up, enter, escape] {
                XCTAssertTrue(view.control(view.input, textView: editor, doCommandBy: command))
            }
            XCTAssertEqual(launched, ["Panel Two", "Panel One"])
            XCTAssertTrue(dismissed)
        }
    }

    func testAliasEditSurvivesRefreshAndEscapeDiscardsChanges() async throws {
        try await withContent { view, catalog in
            var dismissed = false
            view.onDismiss = { dismissed = true }
            type("Panel One", into: view)
            view.editSelectedAlias()
            type("my-alias", into: view)
            view.catalogDidRefresh()
            let editor = NSTextView(frame: .zero)
            XCTAssertTrue(view.control(view.input, textView: editor, doCommandBy: enter))
            XCTAssertEqual(view.input.stringValue, "Panel One")
            let result = try XCTUnwrap(catalog.results(for: "my-alias").first)
            XCTAssertEqual(catalog.alias(for: result), "my-alias")
            view.editSelectedAlias()
            XCTAssertEqual(view.input.stringValue, "my-alias")
            type("discarded", into: view)
            XCTAssertTrue(view.control(view.input, textView: editor, doCommandBy: escape))
            XCTAssertEqual(catalog.alias(for: result), "my-alias")
            XCTAssertFalse(dismissed)
            view.editSelectedAlias()
            type("", into: view)
            XCTAssertTrue(view.control(view.input, textView: editor, doCommandBy: enter))
            XCTAssertTrue(catalog.results(for: "my-alias").isEmpty)
        }
    }

    func testAliasEditorKeepsItsTargetAndOnlySavesOnUnmarkedReturn() async throws {
        try await withContent { view, catalog in
            let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let header = try XCTUnwrap(view.subviews.compactMap { $0 as? NSStackView }.first)
            let pin = try XCTUnwrap(header.arrangedSubviews.compactMap { $0 as? LauncherPinButton }.first)
            let bar = try XCTUnwrap(view.subviews.compactMap { $0 as? LauncherActionBar }.first)
            let table = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? LauncherResultTable)
            let app = try XCTUnwrap(catalog.results(for: "Panel One").first)
            type("Panel", into: view)
            bar.onAction?(.editAlias)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(header.arrangedSubviews.compactMap { $0 as? NSButton }, [pin])
            XCTAssertEqual(view.input.accessibilityLabel(), "应用别名")
            let editor = try XCTUnwrap(view.input.currentEditor() as? NSTextView)
            XCTAssertTrue(window.firstResponder === editor)

            editor.setMarkedText("输入", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(editor.hasMarkedText())
            XCTAssertFalse(view.control(view.input, textView: editor, doCommandBy: enter))
            XCTAssertEqual(catalog.alias(for: app), "")
            editor.insertText("输入", replacementRange: editor.markedRange())
            XCTAssertFalse(editor.hasMarkedText())
            pin.performClick(nil)
            XCTAssertTrue(view.isPinned)
            let click = try mouseEvent(.rightMouseDown, row: 1, table: table, window: window)
            XCTAssertNil(table.menu(for: click))
            XCTAssertEqual(table.selectedRow, 0)
            XCTAssertFalse(table.activate(row: 1))
            XCTAssertEqual(view.input.stringValue, "输入")
            XCTAssertEqual(catalog.alias(for: app), "")

            view.catalogDidRefresh()
            editor.doCommand(by: enter)
            XCTAssertEqual(catalog.results(for: "输入").map(\.id), [app.id])
            XCTAssertEqual(view.input.stringValue, "Panel")
            XCTAssertTrue(view.hasInputFocus)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 5, length: 0))
            XCTAssertTrue(view.isPinned)
            XCTAssertFalse(window.isVisible)
        }
    }

    func testSearchKeepsWindowAndControlsInPlaceWhenCleared() async throws {
        try await withContent { view, catalog in
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = view
            let size = LauncherPanelContent.fullSize
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.size, size)
            catalog.setAlias("p1", for: try XCTUnwrap(catalog.results(for: "Panel One").first))
            type("Panel", into: view)
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.input.frame.width, 300)
            XCTAssertEqual(view.bounds.size, size)
            let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first)
            let bar = try XCTUnwrap(view.subviews.compactMap { $0 as? LauncherActionBar }.first)
            XCTAssertFalse(bar.isHidden)
            XCTAssertLessThan(scroll.frame.minY, bar.frame.minY)
            XCTAssertGreaterThanOrEqual(scroll.contentInsets.bottom, bar.frame.maxY)
            let inspector = try XCTUnwrap(view.subviews.compactMap { $0 as? LauncherAppDetails }.first)
            XCTAssertGreaterThan(inspector.frame.minX, scroll.frame.maxX)
            let table = try XCTUnwrap(scroll.documentView as? NSTableView)
            XCTAssertEqual(table.rowHeight, 52)
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
            cell.layoutSubtreeIfNeeded()
            let host = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSHostingView<TinycastAppRow> }.first)
            XCTAssertGreaterThan(cell.frame.width, 350)
            XCTAssertEqual(host.frame.size, cell.bounds.size)
            XCTAssertEqual(host.rootView.name, "Panel One")
            XCTAssertEqual(host.rootView.alias, "p1")
            XCTAssertEqual(cell.accessibilityLabel(), "Panel One，别名 p1")
            XCTAssertTrue(host.rootView.selected)
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: down))
            XCTAssertFalse(host.rootView.selected)
            let next = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
            let nextHost = try XCTUnwrap(next.subviews.compactMap { $0 as? NSHostingView<TinycastAppRow> }.first)
            XCTAssertTrue(nextHost.rootView.selected)
            XCTAssertEqual(nextHost.rootView.alias, "")
            var opened: [String] = []
            view.onAction = { action, app in
                XCTAssertEqual(action, .open)
                opened.append(app.name)
            }
            bar.onAction?(.open)
            XCTAssertEqual(opened, ["Panel Two"])
            bar.onAction?(.editAlias)
            XCTAssertEqual(view.input.accessibilityLabel(), "应用别名")
            XCTAssertFalse(table.isEnabled)
            XCTAssertEqual(view.bounds.size, size)
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: escape))
            type("p1", into: view)
            XCTAssertEqual(table.numberOfRows, 1)
            XCTAssertEqual(view.bounds.size, size)
            type("unmatched", into: view)
            XCTAssertEqual(view.bounds.size, size)
            XCTAssertFalse(bar.isHidden)
            XCTAssertTrue(scroll.isHidden)
            XCTAssertNil(bar.onAction)
            XCTAssertTrue(view.subviews.compactMap { $0 as? NSTextField }.contains {
                !$0.isHidden && $0.stringValue == "没有找到匹配项"
            })
            XCTAssertTrue(inspector === view.subviews.compactMap { $0 as? LauncherAppDetails }.first)
            var launched = false
            view.onAction = { _, _ in launched = true }
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: enter))
            XCTAssertFalse(launched)
            type("", into: view)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.size, size)
            XCTAssertFalse(bar.isHidden)
            XCTAssertTrue(inspector === view.subviews.compactMap { $0 as? LauncherAppDetails }.first)
            XCTAssertEqual(table.numberOfRows, 2)
            XCTAssertFalse(window.isVisible)
        }
    }

    func testLauncherBrowsesInstalledAppsAndKeepsTheInspectorWhileFiltering() async throws {
        try await withContent { view, catalog in
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let size = view.bounds.size
            XCTAssertEqual(size, LauncherPanelContent.fullSize)
            let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first)
            let table = try XCTUnwrap(scroll.documentView as? LauncherResultTable)
            let inspector = try XCTUnwrap(view.subviews.compactMap { $0 as? LauncherAppDetails }.first)
            XCTAssertFalse(inspector.isHidden)
            XCTAssertLessThan(scroll.frame.maxX, inspector.frame.minX)
            let bar = try XCTUnwrap(view.subviews.compactMap { $0 as? LauncherActionBar }.first)
            XCTAssertFalse(bar.isHidden)
            XCTAssertEqual(bar.frame.height, 60)
            XCTAssertLessThan(scroll.frame.minY, bar.frame.minY)
            XCTAssertGreaterThanOrEqual(scroll.contentInsets.bottom, bar.frame.maxY)
            XCTAssertGreaterThanOrEqual(inspector.frame.minY, bar.frame.maxY)
            XCTAssertEqual(table.numberOfRows, 2)
            XCTAssertEqual(table.selectedRow, 0)

            var opened: [String] = []
            view.onAction = { action, app in
                XCTAssertEqual(action, .open)
                opened.append(app.name)
            }
            let first = try XCTUnwrap(catalog.installedApplications().first)
            let second = try XCTUnwrap(catalog.installedApplications().last)
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
            let host = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSHostingView<TinycastAppRow> }.first)
            let details = try XCTUnwrap(inspector.subviews.compactMap { $0 as? NSHostingView<LauncherAppDetailsContent> }.first)
            let hover = try mouseEvent(.mouseMoved, row: 1, table: table, window: window)
            table.mouseMoved(with: hover)
            XCTAssertTrue(host.rootView.hovered)
            XCTAssertFalse(host.rootView.selected)
            XCTAssertEqual(table.selectedRow, 0)
            XCTAssertEqual(details.rootView.app, first)
            let point = table.convert(hover.locationInWindow, from: nil)
            XCTAssertEqual(table.resultToolTip(at: point), "名称：\(second.name)\n路径：\(second.url.path)")
            XCTAssertTrue(opened.isEmpty)
            bar.onAction?(.open)
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: enter))
            XCTAssertEqual(opened, ["Panel One", "Panel One"])
            opened.removeAll()
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: down))
            XCTAssertTrue(host.rootView.selected)
            XCTAssertEqual(details.rootView.app, second)
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: up))
            table.mouseMoved(with: hover)
            XCTAssertEqual(table.selectedRow, 0)
            XCTAssertTrue(host.rootView.hovered)
            table.mouseExited(with: hover)
            XCTAssertFalse(host.rootView.hovered)
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: down))
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: enter))
            XCTAssertEqual(opened, ["Panel Two"])
            XCTAssertTrue(view.editSelectedAlias())
            type("123", into: view)
            XCTAssertTrue(view.control(view.input, textView: NSTextView(frame: .zero), doCommandBy: enter))
            type("123", into: view)
            XCTAssertEqual(view.input.stringValue, "123")
            XCTAssertEqual(table.numberOfRows, 1)
            XCTAssertEqual(opened, ["Panel Two"])
            type("missing", into: view)
            XCTAssertEqual(table.numberOfRows, 0)
            XCTAssertEqual(view.bounds.size, size)
            type("", into: view)
            XCTAssertEqual(table.numberOfRows, 2)
            XCTAssertEqual(view.bounds.size, size)
            let press = try mouseEvent(.leftMouseDown, row: 0, table: table, window: window)
            let release = try mouseEvent(.leftMouseUp, row: 0, table: table, window: window)
            table.mouseDown(with: press)
            type("Panel Two", into: view)
            table.mouseUp(with: release)
            XCTAssertEqual(opened, ["Panel Two"], "Changing the item under the pointer cancels the click")
            XCTAssertEqual(table.resultToolTip(at: table.convert(release.locationInWindow, from: nil)), "名称：\(second.name)\n路径：\(second.url.path)")
            let filteredCell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
            XCTAssertTrue(filteredCell.accessibilityPerformPress())
            XCTAssertEqual(opened, ["Panel Two", "Panel Two"])
            XCTAssertFalse(window.isVisible)
        }
    }

    private func mouseEvent(_ type: NSEvent.EventType, row: Int, table: NSTableView,
                            window: NSWindow) throws -> NSEvent {
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 1, clickCount: 1, pressure: 0))
    }

    func testSingleClickClosesBeforeOpeningAndCompletionLeavesNextPanelAlone() async throws {
        try await withContent { _, catalog in
            var panels: [NSPanel] = []
            var requested: [URL] = []
            var pending: CheckedContinuation<Void, Never>?
            let openingStarted = XCTestExpectation(description: "Launch request received")
            let openingFinished = XCTestExpectation(description: "Launch request completed")
            let controller = ApplicationLauncherController(catalog: catalog, presentPanel: { panels.append($0) },
                                                           enabledActions: { _ in [.open, .editAlias] }) { action, app in
                XCTAssertEqual(action, .open)
                requested.append(app.url)
                await withCheckedContinuation {
                    pending = $0
                    openingStarted.fulfill()
                }
                openingFinished.fulfill()
            }
            defer { controller.dismiss() }
            controller.toggle()
            let panel = try XCTUnwrap(panels.first)
            let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? LauncherPanelContent }.first)
            view.catalogDidRefresh()
            type("Panel", into: view)
            view.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first)
            let table = try XCTUnwrap(scroll.documentView as? NSTableView)
            let press = try mouseEvent(.leftMouseDown, row: 1, table: table, window: panel)
            let release = try mouseEvent(.leftMouseUp, row: 1, table: table, window: panel)
            // The panel stays ordered out in this fixture. Route from its
            // real hit-tested view, as WindowServer does for a visible panel.
            let container = try XCTUnwrap(panel.contentView)
            let hit = try XCTUnwrap(container.hitTest(container.convert(press.locationInWindow, from: nil)))
            XCTAssertTrue(hit === table || hit.isDescendant(of: table))
            hit.mouseDown(with: press)
            view.catalogDidRefresh()
            hit.mouseUp(with: release)
            XCTAssertNil(panel.delegate, "The source panel must close while handling the click")
            XCTAssertTrue(requested.isEmpty)
            let start = await XCTWaiter.fulfillment(of: [openingStarted], timeout: 2)
            XCTAssertEqual(start, .completed)
            XCTAssertEqual(requested.map(\.lastPathComponent), ["Panel Two.app"])
            let opening = try XCTUnwrap(pending)
            controller.toggle()
            XCTAssertEqual(panels.count, 2)
            let next = try XCTUnwrap(panels.last)
            opening.resume()
            let finish = await XCTWaiter.fulfillment(of: [openingFinished], timeout: 2)
            XCTAssertEqual(finish, .completed)
            XCTAssertTrue(next.delegate === controller)
            XCTAssertEqual(requested.count, 1)
            XCTAssertFalse(panels.contains(where: \.isVisible))
        }
    }
}

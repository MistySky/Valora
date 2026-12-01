import AppKit
import SwiftUI

final class LauncherResultTable: NSTableView, NSViewToolTipOwner {
    var menuForRow: ((Int) -> NSMenu?)?
    var applicationAtRow: ((Int) -> LauncherApplication?)?
    var activateApplication: ((LauncherApplication) -> Void)?
    private var press: (row: Int, applicationID: String)?
    private var pointerArea: NSTrackingArea?
    private weak var hoveredRow: LauncherResultRow?
    private var toolTipWidth: CGFloat = -1

    override func reloadData() {
        setHoveredRow(nil)
        super.reloadData()
        toolTipWidth = -1
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard bounds.width != toolTipWidth else { return }
        toolTipWidth = bounds.width
        removeAllToolTips()
        // Rows pass mouse hits through to this table. Give AppKit a dwell region for
        // each result in document coordinates, so the regions scroll with the rows.
        for index in 0..<numberOfRows {
            addToolTip(rect(ofRow: index), owner: self, userData: nil)
        }
        refreshPointer()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        if let clip = superview as? NSClipView {
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(refreshPointer(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if pointerArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways], owner: self)
            addTrackingArea(area)
            pointerArea = area
        }
        refreshPointer()
    }

    private func resultRow(at point: NSPoint) -> Int? {
        guard isEnabled, visibleRect.contains(point), let root = window?.contentView,
              root.hitTest(convert(point, to: root.superview)) === self else { return nil }
        let index = row(at: point)
        return index >= 0 ? index : nil
    }

    func resultToolTip(at point: NSPoint) -> String? {
        guard let index = resultRow(at: point), let app = applicationAtRow?(index) else { return nil }
        return "名称：\(app.name)\n路径：\(app.url.path)"
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        guard let window else { return "" }
        return resultToolTip(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) ?? ""
    }

    private func setHoveredRow(_ row: LauncherResultRow?) {
        if hoveredRow !== row { hoveredRow?.hovered = false }
        hoveredRow = row
        row?.hovered = true
    }

    private func updateHover(atWindowPoint point: NSPoint) {
        let index = resultRow(at: convert(point, from: nil))
        setHoveredRow(index.flatMap { rowView(atRow: $0, makeIfNecessary: false) as? LauncherResultRow })
    }

    @objc private func refreshPointer(_ notification: Notification? = nil) {
        guard let window, window.isVisible else { return }
        updateHover(atWindowPoint: window.mouseLocationOutsideOfEventStream)
    }

    override func mouseEntered(with event: NSEvent) { updateHover(atWindowPoint: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updateHover(atWindowPoint: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { setHoveredRow(nil) }

    override var isEnabled: Bool {
        didSet { if !isEnabled { setHoveredRow(nil) } }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        press = nil
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard isEnabled, !event.modifierFlags.contains(.control), let app = applicationAtRow?(row) else {
            super.mouseDown(with: event)
            return
        }
        press = (row, app.id)
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else {
            super.mouseUp(with: event)
            return
        }
        self.press = nil
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row == press.row else { return }
        activate(row: row, matching: press.applicationID)
    }

    @discardableResult
    func activate(row: Int, matching id: String? = nil) -> Bool {
        guard isEnabled, let app = applicationAtRow?(row),
              id == nil || app.id == id, let activateApplication else { return false }
        activateApplication(app)
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isEnabled else { return nil }
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return menuForRow?(row)
    }
}

final class LauncherResultRow: NSTableRowView {
    fileprivate var hovered = false {
        didSet { if hovered != oldValue { updateHighlight() } }
    }

    override var isSelected: Bool {
        didSet { updateHighlight() }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    // The table owns a click from mouse-down through mouse-up, including
    // when it lands directly over the SwiftUI content or row margins.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // TinycastAppRow draws the selection inside its continuous rounded outline.
    override func drawSelection(in dirtyRect: NSRect) {}

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }

    private func updateHighlight() {
        for case let cell as LauncherResultCell in subviews {
            cell.setHighlight(selected: isSelected, hovered: hovered)
        }
    }
}

final class LauncherResultCell: NSTableCellView {
    var accessibilityPress: (() -> Bool)?
    private var host: NSHostingView<TinycastAppRow>?

    override func accessibilityPerformPress() -> Bool {
        accessibilityPress?() ?? false
    }

    func display(name: String, alias: String, icon: NSImage) {
        let row = superview as? LauncherResultRow
        let view = TinycastAppRow(name: name, alias: alias, icon: icon,
                                  selected: row?.isSelected ?? false, hovered: row?.hovered ?? false)
        if let host {
            host.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.frame = bounds
            host.autoresizingMask = [.width, .height]
            addSubview(host)
            self.host = host
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
        setAccessibilityLabel(alias.isEmpty ? name : "\(name)，别名 \(alias)")
        setAccessibilitySelected(view.selected)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let row = superview as? LauncherResultRow {
            setHighlight(selected: row.isSelected, hovered: row.hovered)
        }
    }

    // The hosting view draws the row. NSTableView owns click, context menu,
    // drag and keyboard routing, including when the pointer is over the badge.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    fileprivate func setHighlight(selected: Bool, hovered: Bool) {
        guard let host, host.rootView.selected != selected || host.rootView.hovered != hovered else { return }
        var row = host.rootView
        row.selected = selected
        row.hovered = hovered
        host.rootView = row
        setAccessibilitySelected(selected)
    }
}

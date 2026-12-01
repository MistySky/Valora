import AppKit

@MainActor
final class LauncherPinButton: NSButton {
    var onChange: ((Bool) -> Void)?
    private let glyph = NSImageView()

    var isPinned: Bool {
        get { state == .on }
        set {
            state = newValue ? .on : .off
            updateAppearance()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.toggle)
        title = ""
        isBordered = false
        refusesFirstResponder = true
        (cell as? NSButtonCell)?.showsStateBy = []
        target = self
        action = #selector(toggled)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel("固定启动台")
        glyph.setAccessibilityElement(false)
        glyph.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        glyph.imageScaling = .scaleProportionallyDown
        addSubview(glyph)
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func layout() {
        super.layout()
        glyph.frameCenterRotation = 0
        glyph.frame = NSRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18)
        glyph.frameCenterRotation = 35
    }

    private func updateAppearance() {
        glyph.image = NSImage(systemSymbolName: isPinned ? "pin.fill" : "pin", accessibilityDescription: nil)
        glyph.contentTintColor = isPinned ? LauncherPanelSurface.accentColor : .secondaryLabelColor
        toolTip = isPinned ? "取消固定启动台" : "固定启动台"
        setAccessibilityValue(NSNumber(value: isPinned))
        setAccessibilityHelp(isPinned ? "允许切换窗口后收起启动台" : "切换窗口时保持启动台打开")
    }

    @objc private func toggled() {
        updateAppearance()
        onChange?(isPinned)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

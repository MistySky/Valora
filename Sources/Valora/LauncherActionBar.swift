import AppKit

enum LauncherAction: CaseIterable, Hashable {
    case open, revealInFinder, editAlias, quit, restart, showInfo

    fileprivate var presentation: (title: String, symbol: String) {
        switch self {
        case .open: ("打开", "square.grid.2x2.fill")
        case .revealInFinder: ("在访达中显示", "folder")
        case .editAlias: ("编辑别名", "pencil")
        case .quit: ("退出应用", "xmark.octagon")
        case .restart: ("重启应用", "arrow.clockwise")
        case .showInfo: ("显示简介", "info.circle")
        }
    }
}

enum LauncherBarItem: Hashable {
    case action(LauncherAction), more

    static let main: [Self] = [.action(.open), .action(.revealInFinder), .action(.editAlias),
                               .action(.quit), .action(.restart), .action(.showInfo)]

    var presentation: (title: String, symbol: String) {
        switch self {
        case .action(let action): action.presentation
        case .more: ("更多", "ellipsis.circle")
        }
    }

    var shortcut: String? {
        switch self {
        case .action(.open): "↩"
        case .action(.editAlias): "⌘E"
        default: nil
        }
    }
}

@MainActor
final class LauncherActionBar: NSView {
    var onAction: ((LauncherAction) -> Void)?
    var onMenuDidClose: (() -> Void)?
    private(set) var isTrackingMenu = false
    private var enabledActions: Set<LauncherAction> = []
    private var visibleCount = LauncherBarItem.main.count
    private let buttons = (LauncherBarItem.main + [.more]).map { LauncherActionButton(item: $0) }
    private let glass = NSGlassEffectView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        setAccessibilityElement(false)
        glass.style = .clear
        glass.cornerRadius = 14
        glass.contentView = NSView()
        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        glass.setAccessibilityElement(false)
        addSubview(glass)
        for button in buttons {
            button.target = self
            button.action = #selector(execute(_:))
            button.isEnabled = false
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NSWorkspace.shared.notificationCenter
        let name = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        center.removeObserver(self, name: name, object: nil)
        if window != nil {
            center.addObserver(self, selector: #selector(displayOptionsChanged(_:)), name: name, object: nil)
        }
    }

    @objc private func displayOptionsChanged(_ notification: Notification) {
        needsDisplay = true
    }

    func setEnabledActions(_ actions: Set<LauncherAction>) {
        guard actions != enabledActions else { return }
        enabledActions = actions
        updateEnabledButtons()
    }

    private func isEnabled(_ item: LauncherBarItem) -> Bool {
        switch item {
        case .action(let action): enabledActions.contains(action)
        case .more: LauncherBarItem.main.dropFirst(visibleCount).contains(where: { isEnabled($0) })
        }
    }

    private func updateEnabledButtons() {
        for button in buttons { button.isEnabled = isEnabled(button.item) }
    }

    override func layout() {
        super.layout()
        let total = LauncherBarItem.main.count
        let capacity = max(1, Int(bounds.width / 82))
        let hasOverflow = capacity < total
        let directCount = hasOverflow ? capacity - 1 : total
        if directCount != visibleCount {
            visibleCount = directCount
            updateEnabledButtons()
        }
        let columns = directCount + (hasOverflow ? 1 : 0)
        for (index, button) in buttons.enumerated() {
            let more = button.item == .more
            button.isHidden = more ? !hasOverflow : index >= directCount
            guard !button.isHidden else { continue }
            let column = more ? directCount : index
            let left = (bounds.width * CGFloat(column) / CGFloat(columns)).rounded(.down)
            let right = (bounds.width * CGFloat(column + 1) / CGFloat(columns)).rounded(.down)
            button.frame = NSRect(x: left, y: 0, width: right - left, height: bounds.height)
        }
    }

    @objc private func execute(_ sender: LauncherActionButton) {
        guard sender.isEnabled else { return }
        if case .action(let action) = sender.item {
            onAction?(action)
            return
        }
        guard let menu = actionMenu(for: sender) else { return }
        isTrackingMenu = true
        defer {
            isTrackingMenu = false
            onMenuDidClose?()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 4, y: sender.isFlipped ? 0 : sender.bounds.height), in: sender)
    }

    func actionMenu(for button: NSButton) -> NSMenu? {
        guard let button = button as? LauncherActionButton, !button.isHidden, button.item == .more else { return nil }
        let menu = NSMenu(title: button.item.presentation.title)
        menu.autoenablesItems = false
        for case .action(let action) in LauncherBarItem.main.dropFirst(visibleCount) {
            add(action, to: menu)
        }
        return menu
    }

    private func add(_ action: LauncherAction, to menu: NSMenu) {
        let item = menu.addItem(withTitle: action.presentation.title, action: #selector(chooseMenuAction(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: action.presentation.symbol, accessibilityDescription: nil)
        item.isEnabled = enabledActions.contains(action)
        // App selection can change during menu tracking. Use the action target captured when the menu opened.
        let handle = onAction
        item.representedObject = { handle?(action) } as () -> Void
    }

    @objc private func chooseMenuAction(_ item: NSMenuItem) {
        guard item.isEnabled, let perform = item.representedObject as? () -> Void else { return }
        perform()
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        glass.isHidden = opaque
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(opaque ? 1 : 0.30).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class LauncherActionButton: NSButton {
    private let symbolView = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    let item: LauncherBarItem

    init(item: LauncherBarItem) {
        self.item = item
        let title = item.presentation.title
        super.init(frame: .zero)
        self.title = ""
        setButtonType(.momentaryPushIn)
        bezelStyle = .accessoryBarAction
        showsBorderOnlyWhileMouseInside = true
        refusesFirstResponder = true
        setAccessibilityLabel(title)
        switch item {
        case .more:
            setAccessibilityRole(.popUpButton)
            toolTip = "查看其他应用操作"
        case .action: toolTip = title
        }
        setAccessibilityHelp(item.shortcut.map { title + "（" + $0 + "）" } ?? toolTip)

        symbolView.imageScaling = .scaleProportionallyDown
        symbolView.setAccessibilityElement(false)
        caption.alignment = .center
        caption.setAccessibilityElement(false)
        let contents = NSStackView(views: [symbolView, caption])
        contents.orientation = .vertical
        contents.alignment = .centerX
        contents.spacing = 2
        contents.setAccessibilityElement(false)
        contents.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contents)
        let preferredHeight = symbolView.heightAnchor.constraint(equalToConstant: 28)
        preferredHeight.priority = .defaultHigh
        let maximumHeight = symbolView.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, constant: -16)
        maximumHeight.priority = NSLayoutConstraint.Priority(999)
        NSLayoutConstraint.activate([
            contents.centerXAnchor.constraint(equalTo: centerXAnchor),
            contents.centerYAnchor.constraint(equalTo: centerYAnchor),
            symbolView.widthAnchor.constraint(equalToConstant: 28),
            maximumHeight,
            preferredHeight
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override var isEnabled: Bool {
        didSet {
            if isEnabled != oldValue { updateColors() }
        }
    }

    private func updateColors() {
        let disabled = NSColor.disabledControlTextColor
        let primary = item == .action(.open)
        symbolView.image = LauncherActionBarGlyphs.image(for: item, enabled: isEnabled)
        symbolView.contentTintColor = isEnabled ? (primary ? nil : LauncherActionBarGlyphs.ink) : disabled
        caption.attributedStringValue = NSAttributedString(string: item.presentation.title, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: isEnabled ? (primary ? LauncherPanelSurface.accentColor : LauncherActionBarGlyphs.caption) : disabled
        ])
    }

    // AppKit handles tracking and activation over the whole tile, including its labels.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

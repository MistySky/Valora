import AppKit

@MainActor
final class LauncherPanelContent: LauncherPanelSurface, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let headerHeight: CGFloat = 60
    static let fullSize = NSSize(width: 800, height: 600)
    private static let resultLimit = 20
    private static let actionBarHeight: CGFloat = 60
    private static let placeholderColor = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                           .accessibilityHighContrastDarkAqua]) {
        case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua: .secondaryLabelColor
        case .darkAqua: .white.withAlphaComponent(0.58)
        default: .black.withAlphaComponent(0.36)
        }
    }
    private let catalog: LauncherCatalog
    private let enabledActions: (LauncherApplication) -> Set<LauncherAction>
    let input = NSTextField()
    private let symbol = NSImageView()
    private let scope = NSBox()
    private let subject = NSTextField(labelWithString: "")
    private let pinButton = LauncherPinButton()
    private var details: LauncherAppDetails?
    private let headerRule = NSBox()
    private let columnRule = NSBox()
    private let actionBar = LauncherActionBar()
    private let scroll = NSScrollView()
    private let table = LauncherResultTable()
    private let status = NSTextField(labelWithString: "")
    private let icons = NSCache<NSURL, NSImage>()
    private var applications: [LauncherApplication] = []
    private var editing: LauncherApplication?
    private var savedInputSelection: (text: String, range: NSRange)?
    private var savedQuery = ""
    private var catalogReady = false
    private var reloadingList = false
    private let header = NSStackView()
    var onAction: ((LauncherAction, LauncherApplication) -> Void)?
    var onDismiss: (() -> Void)?
    var onMenuDidClose: (() -> Void)?
    var isTrackingActionMenu: Bool { actionBar.isTrackingMenu }
    var onPinChange: ((Bool) -> Void)?
    var isPinned: Bool {
        get { pinButton.isPinned }
        set { pinButton.isPinned = newValue }
    }

    init(catalog: LauncherCatalog,
         enabledActions: @escaping (LauncherApplication) -> Set<LauncherAction>) {
        self.catalog = catalog
        self.enabledActions = enabledActions
        super.init(frame: NSRect(origin: .zero, size: Self.fullSize))
        icons.countLimit = 32
        configureHeader()
        configureResults()
        render()
    }

    required init?(coder: NSCoder) { nil }

    private func configureHeader() {
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.usesSingleLineMode = true
        input.font = .systemFont(ofSize: 19)
        input.delegate = self
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        symbol.contentTintColor = .secondaryLabelColor
        symbol.symbolConfiguration = .init(pointSize: 18, weight: .medium)
        subject.font = .systemFont(ofSize: 13, weight: .medium)
        subject.textColor = .secondaryLabelColor
        subject.lineBreakMode = .byTruncatingTail
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subject.widthAnchor.constraint(lessThanOrEqualToConstant: 120).isActive = true
        let scopeLabel = NSTextField(labelWithString: "应用")
        scopeLabel.font = .systemFont(ofSize: 13)
        scopeLabel.textColor = .textColor
        scopeLabel.translatesAutoresizingMaskIntoConstraints = false
        scope.boxType = .custom
        scope.titlePosition = .noTitle
        scope.contentViewMargins = .zero
        scope.cornerRadius = 8
        scope.borderWidth = 0.5
        scope.borderColor = .separatorColor
        scope.fillColor = .controlBackgroundColor
        scope.contentView?.addSubview(scopeLabel)
        NSLayoutConstraint.activate([
            scope.widthAnchor.constraint(equalToConstant: 40),
            scope.heightAnchor.constraint(equalToConstant: 25),
            scopeLabel.centerXAnchor.constraint(equalTo: scope.centerXAnchor),
            scopeLabel.centerYAnchor.constraint(equalTo: scope.centerYAnchor)
        ])

        pinButton.onChange = { [weak self] pinned in self?.onPinChange?(pinned) }
        let dragSpace = NSView()
        dragSpace.setAccessibilityElement(false)
        for item in [scope, symbol, subject, input, dragSpace, pinButton] as [NSView] {
            header.addArrangedSubview(item)
        }
        header.orientation = .horizontal
        header.distribution = .fill
        header.spacing = 8
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        let dragWidth = dragSpace.widthAnchor.constraint(equalToConstant: 48)
        dragWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight), dragWidth,
            symbol.widthAnchor.constraint(equalToConstant: 22),
            pinButton.widthAnchor.constraint(equalToConstant: 44),
            pinButton.heightAnchor.constraint(equalTo: pinButton.widthAnchor)
        ])
        setEditingAppearance()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        let local = convert(point, from: superview)
        guard local.y >= bounds.maxY - Self.headerHeight else { return hit }
        if hit is NSTextView { return hit }
        for control in [input, pinButton] as [NSView] {
            if hit === control || hit.isDescendant(of: control) { return hit }
        }
        return self
    }

    var hasInputFocus: Bool {
        guard let editor = input.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    func rememberInputSelection() {
        guard let editor = input.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
        savedInputSelection = (editor.string, editor.selectedRange())
    }

    func focusInput() {
        guard !hasInputFocus, let window, window.makeFirstResponder(input),
              let editor = input.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
        let length = (editor.string as NSString).length
        let selection = savedInputSelection
        if let selection, selection.text == editor.string, NSMaxRange(selection.range) <= length {
            editor.setSelectedRange(selection.range)
        } else {
            editor.setSelectedRange(NSRange(location: length, length: 0))
        }
    }

    func refreshInsertionPoint() {
        guard window?.isKeyWindow == true, let editor = input.currentEditor() as? NSTextView,
              window?.firstResponder === editor,
              !editor.hasMarkedText(), editor.selectedRange().length == 0 else { return }
        editor.updateInsertionPointStateAndRestartTimer(true)
    }

    /// Empty space in the header or result list can begin a drag. Inside the text field,
    /// a click without movement still places the insertion point at the clicked end.
    func clickForPossibleWindowDrag(at windowPoint: NSPoint) -> (() -> Void)? {
        let point = convert(windowPoint, from: nil)
        guard bounds.contains(point) else { return nil }
        if point.y < bounds.maxY - Self.headerHeight {
            guard editing == nil, !actionBar.frame.contains(point) else { return nil }
            if scroll.isHidden {
                let right = columnRule.isHidden ? bounds.maxX : columnRule.frame.minX
                guard !status.isHidden, point.x < right, point.y >= actionBar.frame.maxY else { return nil }
            } else {
                let clip = scroll.contentView
                guard clip.bounds.contains(clip.convert(windowPoint, from: nil)),
                      table.row(at: table.convert(windowPoint, from: nil)) < 0,
                      let hit = super.hitTest(convert(point, to: superview)),
                      hit === table || hit === clip else { return nil }
            }
            return { [weak self] in self?.focusInput() }
        }
        if pinButton.bounds.contains(pinButton.convert(windowPoint, from: nil)) { return nil }
        let fieldPoint = input.convert(windowPoint, from: nil)
        guard input.bounds.contains(fieldPoint) else {
            return { [weak self] in self?.focusInput() }
        }

        let length = (input.stringValue as NSString).length
        if let editor = input.currentEditor() as? NSTextView, !editor.string.isEmpty {
            guard !editor.hasMarkedText(), let window else { return nil }
            // The field editor can be horizontally scrolled or use a right-to-left script.
            // Its glyph bounds are already expressed in screen coordinates, including both.
            let editorLength = (editor.string as NSString).length
            let ink = editor.firstRect(forCharacterRange: NSRange(location: 0, length: editorLength), actualRange: nil)
            let x = window.convertPoint(toScreen: windowPoint).x
            guard ink.width > 0, x < ink.minX - 3 || x > ink.maxX + 3 else { return nil }
            let caret = editor.characterIndexForInsertion(at: editor.convert(windowPoint, from: nil))
            return placeCaret(at: min(caret, editorLength))
        }
        if length > 0 {
            // Inactive field. Let AppKit select any text under the pointer normally.
            let textWidth = input.cell?.cellSize.width ?? input.bounds.width
            guard input.alignment != .right, input.userInterfaceLayoutDirection == .leftToRight,
                  fieldPoint.x > textWidth + 3 else { return nil }
        }
        return placeCaret(at: length)
    }

    private func placeCaret(at index: Int) -> () -> Void {
        { [weak self] in
            guard let self else { return }
            focusInput()
            guard let editor = input.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
            editor.setSelectedRange(NSRange(location: min(index, (editor.string as NSString).length), length: 0))
        }
    }

    private func configureResults() {
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 52
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("application"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.applicationAtRow = { [weak self] row in
            guard let self, editing == nil, applications.indices.contains(row) else { return nil }
            return applications[row]
        }
        table.activateApplication = { [weak self] app in self?.onAction?(.open, app) }
        table.setAccessibilityLabel("搜索结果")
        table.menuForRow = { [weak self] row in self?.aliasMenu(for: row) }
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        status.font = .systemFont(ofSize: 13)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        headerRule.boxType = .separator
        columnRule.boxType = .separator
        columnRule.isHidden = true
        actionBar.onMenuDidClose = { [weak self] in self?.onMenuDidClose?() }
        for view in [headerRule, scroll, status, columnRule, actionBar] { addSubview(view) }
    }

    override func layout() {
        super.layout()
        let headerBottom = bounds.height - Self.headerHeight
        headerRule.isHidden = headerBottom <= 0
        headerRule.frame = NSRect(x: 0, y: max(0, headerBottom - 1), width: bounds.width, height: 1)
        let inset: CGFloat = 10
        actionBar.frame = NSRect(x: inset, y: inset, width: max(0, bounds.width - 2 * inset),
                                 height: min(Self.actionBarHeight, max(0, headerBottom - 2 * inset)))
        let showInspector = bounds.width >= 520
        columnRule.isHidden = !showInspector
        if showInspector, details == nil {
            let inspector = LauncherAppDetails()
            details = inspector
            addSubview(inspector, positioned: .below, relativeTo: actionBar)
            updateDetails()
        } else if !showInspector, let inspector = details {
            inspector.clear()
            inspector.removeFromSuperview()
            details = nil
        }
        let split = showInspector ? (bounds.width * 0.59).rounded() : bounds.width
        let bodyBottom = actionBar.frame.maxY
        let bodyHeight = max(0, headerBottom - bodyBottom)
        columnRule.frame = NSRect(x: split, y: 0, width: 1, height: max(0, headerBottom))
        scroll.frame = NSRect(x: 10, y: 0, width: max(0, split - 20), height: max(0, headerBottom - 10))
        let scrollBottom = bodyBottom + 4
        if scroll.contentInsets.bottom != scrollBottom {
            scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: scrollBottom, right: 0)
        }
        status.frame = NSRect(x: 16, y: max(bodyBottom, headerBottom - 46), width: max(0, split - 32), height: 24)
        details?.frame = NSRect(x: split + 1, y: bodyBottom, width: max(0, bounds.width - split - 1), height: bodyHeight)
    }

    func catalogDidRefresh() {
        catalogReady = true
        if editing == nil { render(keeping: selectedApplication?.id) }
    }

    func controlTextDidChange(_ notification: Notification) {
        if editing == nil { render() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            if editing != nil { endAliasEditing() } else { onDismiss?() }
        case #selector(NSResponder.insertNewline(_:)):
            if editing != nil { saveAlias() }
            else { openSelection() }
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard editing == nil, !applications.isEmpty else { return false }
            let delta = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let row = min(applications.count - 1, max(0, table.selectedRow + delta))
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            reveal(row: row)
        default: return false
        }
        return true
    }

    private func reveal(row: Int) {
        table.scrollRowToVisible(row)
        // The floating bar covers part of the scroll view. Keep keyboard-selected rows above its glass.
        guard actionBar.frame.height > 0 else { return }
        let rect = convert(table.rect(ofRow: row), from: table)
        let covered = actionBar.frame.maxY + 4 - rect.minY
        guard covered > 0 else { return }
        let clip = scroll.contentView
        let target = clip.bounds.offsetBy(dx: 0, dy: clip.isFlipped ? covered : -covered)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private var selectedApplication: LauncherApplication? {
        applications.indices.contains(table.selectedRow) ? applications[table.selectedRow] : nil
    }

    private func openSelection() {
        guard editing == nil, let app = selectedApplication,
              (input.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        onAction?(.open, app)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !reloadingList { updateSelection() }
    }

    private func updateSelection() {
        updateAvailableActions()
        updateDetails()
    }

    func runningStateDidChange(for bundleID: String) {
        guard selectedApplication?.id == bundleID.lowercased() else { return }
        updateAvailableActions()
    }

    private func updateAvailableActions() {
        guard editing == nil, let app = selectedApplication else {
            actionBar.setEnabledActions([])
            actionBar.onAction = nil
            return
        }
        actionBar.setEnabledActions(enabledActions(app))
        // The copy and overflow menus keep the target that was selected when opened.
        actionBar.onAction = { [weak self] action in
            guard let self, editing == nil,
                  (input.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            if action == .editAlias {
                editAlias(for: app)
            } else {
                onAction?(action, app)
            }
        }
    }

    private func updateDetails() {
        guard let details else { return }
        guard let app = selectedApplication else { details.clear(); return }
        details.select(app, icon: icon(for: app))
    }

    private func icon(for app: LauncherApplication) -> NSImage {
        let key = app.url as NSURL
        if let cached = icons.object(forKey: key) { return cached }
        let image = LauncherApplicationIcon.load(app)
        icons.setObject(image, forKey: key)
        return image
    }

    private func render(keeping selectionID: String? = nil) {
        let query = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            applications = catalog.recentApplications(limit: Self.resultLimit)
        } else {
            applications = editing == nil ? catalog.results(for: query, limit: Self.resultLimit) : []
        }
        let hasResults = !applications.isEmpty
        status.isHidden = hasResults
        status.stringValue = catalogReady ? (query.isEmpty ? "没有可显示的结果" : "没有找到匹配项") : "正在读取应用和系统设置…"
        scroll.isHidden = !hasResults
        reloadingList = true
        table.reloadData()
        if hasResults {
            let row = selectionID.flatMap { id in applications.firstIndex { $0.id == id } } ?? 0
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            reveal(row: row)
        }
        reloadingList = false
        updateSelection()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { applications.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("launcherResultCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? LauncherResultCell ?? LauncherResultCell()
        cell.identifier = identifier
        let app = applications[row]
        cell.display(name: app.name, alias: catalog.alias(for: app), icon: icon(for: app))
        cell.accessibilityPress = { [weak table, weak cell] in
            guard let table, let cell else { return false }
            return table.activate(row: table.row(for: cell))
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let identifier = NSUserInterfaceItemIdentifier("launcherResultRow")
        let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? LauncherResultRow ?? LauncherResultRow()
        view.identifier = identifier
        return view
    }

    @discardableResult func editSelectedAlias() -> Bool {
        guard editing == nil, let app = selectedApplication,
              (input.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return false }
        editAlias(for: app)
        return true
    }

    private func aliasMenu(for row: Int) -> NSMenu? {
        guard applications.indices.contains(row) else { return nil }
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "编辑别名…", action: #selector(editAliasFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = applications[row].id
        return menu
    }

    @objc private func editAliasFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let row = applications.firstIndex(where: { $0.id == id }) else { return }
        editAlias(for: applications[row])
    }

    private func editAlias(for app: LauncherApplication) {
        guard editing == nil,
              (input.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        savedQuery = input.stringValue
        editing = app
        updateAvailableActions()
        setEditingAppearance()
        input.stringValue = catalog.alias(for: app)
        table.isEnabled = false
        window?.makeFirstResponder(input)
        input.currentEditor()?.selectAll(nil)
    }

    private func saveAlias() {
        guard let editing else { return }
        catalog.setAlias(input.stringValue, for: editing)
        endAliasEditing()
    }

    private func endAliasEditing() {
        let id = editing?.id
        editing = nil
        table.isEnabled = true
        setEditingAppearance()
        input.stringValue = savedQuery
        render(keeping: id)
        window?.makeFirstResponder(input)
        input.currentEditor()?.selectedRange = NSRange(location: (savedQuery as NSString).length, length: 0)
    }

    private func setEditingAppearance() {
        let isEditing = editing != nil
        subject.stringValue = editing?.name ?? ""
        subject.isHidden = !isEditing
        scope.isHidden = isEditing
        symbol.isHidden = !isEditing
        symbol.image = isEditing ? NSImage(systemSymbolName: "pencil", accessibilityDescription: nil) : nil
        input.placeholderAttributedString = NSAttributedString(
            string: isEditing ? "输入别名" : "搜索应用或系统设置",
            attributes: [.foregroundColor: Self.placeholderColor, .font: NSFont.systemFont(ofSize: 19)]
        )
        input.setAccessibilityLabel(isEditing ? (editing?.openURL == nil ? "应用别名" : "设置别名") : "搜索应用或系统设置")
    }
}

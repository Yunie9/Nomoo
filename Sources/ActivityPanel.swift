import AppKit

@MainActor
final class ActivityPanel: NSWindow {
    let activity: ActivityView
    private let returnFocus: WindowFocus
    private let outsideClick = OutsideClickDismissal()
    var didDismiss: (() -> Void)?

    init(center: ActivityCenter, owner: NSWindow) {
        returnFocus = WindowFocus(owner)
        let size = NSSize(width:min(610,owner.frame.width-32),height:min(504,max(352,owner.frame.height-40)))
        activity = ActivityView(center: center, frame: NSRect(origin: .zero, size: size))
        super.init(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false)
        isReleasedWhenClosed = false
        contentView = activity
        WindowGlass.install(in:self)
        activity.dismiss = { [weak self] in self?.dismiss(restore: false) }
        refreshLanguage()
        setFrameOrigin(NSPoint(x:owner.frame.midX-size.width/2,y:owner.frame.midY-size.height/2))
    }

    func refreshLanguage() {
        title = localized("Activity")
        activity.refreshLanguage()
    }

    func present() {
        outsideClick.start(self) { [weak self] in self?.dismiss(restore: false) }
        activity.setPresented(true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(activity.search)
    }

    func dismiss(restore: Bool) {
        outsideClick.stop()
        activity.setPresented(false)
        let restoreFocus = restore && isKeyWindow
        super.close()
        if restoreFocus { returnFocus.restore() }
        didDismiss?()
    }

    override func close() {
        guard attachedSheet == nil else { return }
        dismiss(restore:true)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleAuxiliaryClose(event, closeAction:close) || activity.handleShortcut(event) { return true }
        return super.performKeyEquivalent(with:event)
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func sendEvent(_ event: NSEvent) {
        if !activity.handleEvent(event) { super.sendEvent(event) }
    }
}

final class ActivityView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private let scroll = NSScrollView()
    private let openTab = NSButton()
    var dismiss: (() -> Void)?
    var openInTab: (() -> Bool)? {
        didSet { openTab.isHidden = openInTab == nil }
    }
    @objc private func promote() {
        if openInTab?() == true { dismiss?() }
    }

    func copyState(from other: ActivityView) {
        mode = other.mode
        needsLayout = true
        picker.selectedSegment = mode
        filter.state = other.filter.state
        queries = other.queries
        selections = other.selections
        selections[mode] = other.selected?.id
        search.stringValue = other.search.stringValue
        refresh(reset: true)
    }

    private struct Row {
        let id: String
        let group: String
        let name: String
        let detail: String
        let value: String
        let symbol: String
        let unread: Bool
        let object: ActivityCenter.StatusItem?
        var canJump = true
    }

    private let centerStore: ActivityCenter
    private let picker = NSSegmentedControl(labels:["",""],trackingMode:.selectOne,target:nil,action:nil)
    private let nextUnread = NSButton()
    let search = NSSearchField()
    private let table = NSTableView()
    private let filter = NSButton(checkboxWithTitle:"",target:nil,action:nil)
    private let mark = NSButton()
    private let clear = NSButton()
    private let hint = ShortcutHint()
    private let empty = NSTextField(labelWithString:"")
    private var rows: [Row] = []
    private var groupCounts: [String: Int] = [:]
    private var statusItems: [ActivityCenter.StatusItem] = []
    private var queries = ["",""]
    private var selections: [String?] = [nil,nil]
    private var mode = 0
    private var editingStatus = false
    private var selected: Row? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    required init?(coder: NSCoder) { nil }

    init(center: ActivityCenter, frame: NSRect) {
        centerStore = center
        super.init(frame: frame)
        clipsToBounds = true
        openTab.isBordered = false
        openTab.isHidden = true
        openTab.target = self
        openTab.action = #selector(promote)
        addSubview(openTab)
        nextUnread.title = ""
        nextUnread.imagePosition = .imageOnly
        nextUnread.isBordered = false
        NotificationCenter.default.addObserver(self,selector:#selector(refreshShortcutHints),
                                               name:NomooShortcuts.changed,object:nil)
        nextUnread.target = self
        nextUnread.action = #selector(jumpNext)
        addSubview(nextUnread)
        picker.target = self
        picker.action = #selector(toggleMode)
        mode = center.records.contains(where: \.unread) ? 0 : 1
        picker.selectedSegment = mode
        search.delegate = self
        search.sendsSearchStringImmediately = true
        filter.target = self
        filter.action = #selector(filterChanged)
        for (i,button) in [clear,mark].enumerated() {
            button.bezelStyle = .inline
            button.target = self
            button.action = i == 0 ? #selector(clearRows) : #selector(markRows)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let col = NSTableColumn(identifier:.init("row"))
        table.intercellSpacing = NSSize(width:0,height:2)
        col.width = max(1, frame.width - 24)
        table.addTableColumn(col)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .fullWidth
        scroll.borderType = .noBorder
        table.backgroundColor = .clear
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clickedRow)
        let menu = NSMenu()
        menu.delegate = self
        let read = menu.addItem(withTitle:"", action:#selector(readOne(_:)), keyEquivalent:"")
        read.target = self
        table.menu = menu
        scroll.documentView = table
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        for view in [picker,search,filter,mark,clear,scroll,empty,hint] as [NSView] { addSubview(view) }
        refreshLanguage()
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let top = (window as? ActivityPanel)?.contentLayoutRect.maxY ?? bounds.height
        let compact = width < 460
        let pickerWidth = max(0, min(300, width - 92))
        picker.frame = NSRect(x:(width-pickerWidth)/2,y:top-44,width:pickerWidth,height:28)
        openTab.frame = NSRect(x:12,y:top-44,width:28,height:28)
        nextUnread.frame = NSRect(x:width-43,y:top-44,width:28,height:28)
        search.frame = NSRect(x:18,y:top-80,width:max(0,width-36),height:26)
        filter.frame = NSRect(x:20,y:top-110,width:max(0,width-(compact ? 40 : 328)),height:22)
        let y = top - (compact && mode == 0 ? 136 : 110)
        let buttonWidth = max(0, min(136, (width-36)/2))
        clear.frame = NSRect(x:width-16-buttonWidth,y:y,width:buttonWidth,height:22)
        mark.frame = NSRect(x:width-20-2*buttonWidth,y:y,width:buttonWidth,height:22)
        scroll.frame = NSRect(x:12,y:38,width:max(0,width-24),height:max(0,y-47))
        hint.frame = NSRect(x:20,y:7,width:max(0,width-40),height:22)
        empty.frame = NSRect(x:20,y:scroll.frame.midY-10,width:max(0,width-40),height:22)
    }

    func refreshLanguage() {
        let labelTab = localized("Open in Tab")
        openTab.image = NSImage(systemSymbolName:"rectangle.badge.plus",accessibilityDescription:labelTab)
        openTab.setAccessibilityLabel(labelTab)
        openTab.toolTip = labelTab
        table.setAccessibilityLabel(localized("Activity"))
        table.menu?.items.first?.title = localized("Mark as read")
        picker.setLabel(localized("Status"), forSegment:1)
        filter.title = localized("Unread only")
        let label = localized("Go to Unread Terminal")
        nextUnread.image = NSImage(systemSymbolName:"arrow.down.circle",accessibilityDescription:label)
        nextUnread.setAccessibilityLabel(label)
        if centerStore.views.contains(self) { refresh() }
    }

    @objc private func refreshShortcutHints() {
        if mode == 1 {
            mark.isEnabled = selected?.object != nil
            clear.isEnabled = mark.isEnabled
        }
        let nextTitle = localized("Go to Unread Terminal")
        nextUnread.toolTip = nextUnread.isEnabled ? NomooShortcuts.tooltip(nextTitle, "jumpToUnread") : nextTitle
        picker.toolTip = NomooShortcuts.tooltip(localized("Switch view"), fixed:["⇥"])
        search.toolTip = actionHint(search.placeholderString ?? "", "activitySearch")
        filter.toolTip = actionHint(filter.title, "activityUnreadOnly")
        mark.toolTip = mark.isEnabled ? actionHint(mark.title, mode == 0 ? "activityReadAll" : "activityEditStatus") : mark.title
        clear.toolTip = clear.isEnabled ? actionHint(clear.title, mode == 0 ? "activityClearRead" : "activityRemove") : clear.title
        hint.show([
            rows.isEmpty ? nil : .init("↑↓", "Select"),
            selected?.canJump == true ? .init("↩", "Go to source") : nil,
            .init("⇥", "Switch view"), dismiss == nil ? .binding("closeFocusedItem", "Close") : .init("Esc", "Close"),
            mode == 0 && !editingQuery("activityUnreadOnly") ? .binding("activityUnreadOnly", "Unread only") : nil,
            mode == 1 && mark.isEnabled && !editingQuery("activityEditStatus") ? .binding("activityEditStatus", "Edit Status") : nil
        ])
        let visible = table.rows(in:table.visibleRect)
        for index in visible.location..<NSMaxRange(visible) {
            if let cell = table.view(atColumn:0,row:index,makeIfNecessary:false) as? SidebarCell {
                updateRowHints(cell, selected:index == table.selectedRow)
            }
        }
    }

    // Let the field editor handle text shortcuts, even when the same stroke removes a row.
    private func editingQuery(_ id: String) -> Bool {
        guard search.currentEditor() != nil, let stroke = NomooShortcuts.current[id], !stroke.isEmpty else { return false }
        if ["cut","copy","paste","selectAll","undo","redo"].contains(where: { NomooShortcuts.current[$0] == stroke }) {
            return true
        }
        let (key, modifiers) = NomooShortcuts.equivalent(id)
        if key == "\u{8}" || key == "\u{f728}" { return !search.stringValue.isEmpty }
        // Option-only printable keys can produce characters or start a composition.
        return modifiers.contains(.option) && modifiers.intersection([.command,.control]).isEmpty &&
               key.unicodeScalars.first.map { $0.value < 0xF700 } == true
    }

    private func actionHint(_ title: String, _ id: String) -> String {
        editingQuery(id) ? title : NomooShortcuts.tooltip(title, id)
    }

    private func updateRowHints(_ cell: SidebarCell, selected: Bool) {
        for button in cell.actions {
            guard let title = button.accessibilityLabel(), let action = button.action else { continue }
            let id: String
            switch action {
            case #selector(editOne(_:)): id = "activityEditStatus"
            case #selector(markOne(_:)): id = "activityMarkRead"
            default: id = "activityRemove"
            }
            button.toolTip = selected ? actionHint(title, id) : title
        }
    }

    private var firstPresentation = true
    func setPresented(_ visible: Bool) {
        if visible {
            centerStore.views.add(self)
            refresh(reset: firstPresentation)
            firstPresentation = false
        } else {
            centerStore.views.remove(self)
        }
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !editingStatus, window?.attachedSheet == nil, NSApp.modalWindow == nil,
              (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return false }
        guard let id = NomooShortcuts.activityAction(event), !editingQuery(id) else {
            return false
        }
        guard !event.isARepeat else { return true }
        switch id {
        case "activitySearch": search.selectText(nil)
        case "activityUnreadOnly" where mode == 0: filter.performClick(nil)
        case "activityMarkRead":
            if let row = selected, row.unread { centerStore.read([row.id]) }
        case "activityReadAll" where mode == 0 && mark.isEnabled: markRows()
        case "activityClearRead" where mode == 0 && clear.isEnabled: clearRows()
        case "activityEditStatus" where mode == 1: markRows()
        case "activityRemove":
            if let row = selected { remove(row) }
        default: break
        }
        return true
    }

    @objc private func jumpNext() {
        if centerStore.jump() { dismiss?() }
        else { hint.show([], message: localized("Source unavailable")) }
    }

    func handleEvent(_ event: NSEvent) -> Bool {
        // Group labels share a table row with the first item. Clicking the label
        // must not select, jump to, or mark that item as read.
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            let point = table.convert(event.locationInWindow, from: nil)
            if table.visibleRect.contains(point) {
                let row = table.row(at: point)
                if rows.indices.contains(row), starts(row), point.y < table.rect(ofRow: row).maxY - 52 { return true }
            }
        }
        if event.type == .keyDown, !editingStatus, window?.attachedSheet == nil, NSApp.modalWindow == nil,
           (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
           event.modifierFlags.intersection([.command,.control,.option]).isEmpty {
            if event.isARepeat && [53,48,36,76].contains(event.keyCode) { return true }
            switch event.keyCode {
            case 53 where dismiss != nil: window?.close(); return true
            case 48: picker.selectedSegment = 1 - mode; toggleMode(); return true
            case 36,76: go(); return true
            case 125,126:
                guard !rows.isEmpty else { return true }
                let index = min(rows.count-1,max(0,table.selectedRow + (event.keyCode == 125 ? 1 : -1)))
                table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
                table.scrollRowToVisible(index)
                return true
            default: break
            }
        }
        return false
    }

    @objc private func toggleMode() {
        queries[mode] = search.stringValue
        selections[mode] = selected?.id
        mode = picker.selectedSegment
        needsLayout = true
        search.stringValue = queries[mode]
        refresh(reset:true)
        window?.makeFirstResponder(search)
    }
    func controlTextDidChange(_ obj: Notification) { filterChanged() }
    func controlTextDidBeginEditing(_ obj: Notification) { refreshShortcutHints() }
    func controlTextDidEndEditing(_ obj: Notification) { refreshShortcutHints() }
    func tableViewSelectionDidChange(_ notification: Notification) { refreshShortcutHints() }
    @objc private func filterChanged() { selections[mode] = nil; refresh(reset: true, filtering: true) }

    func refresh(reset: Bool = false, filtering: Bool = false) {
        let prior = reset ? selections[mode] : selected?.id
        let query = search.stringValue
        let records = centerStore.records
        let count = records.filter(\.unread).count
        nextUnread.isEnabled = count > 0
        picker.setLabel(localized("Notifications") + (count > 0 ? "  \(count)" : ""),forSegment:0)
        search.placeholderString = localized(mode == 0 ? "Search notifications" : "Search by status or name")
        filter.isHidden = mode != 0
        table.menu?.items.first?.isHidden = mode != 0
        rows.removeAll(keepingCapacity:true)
        if mode == 0 {
            mark.title = localized("Mark all as read")
            clear.title = localized("Clear read")
            statusItems.removeAll()
            let time = RelativeDateTimeFormatter()
            let language = AppLanguage.current
            if language != .system { time.locale = Locale(identifier:language.rawValue) }
            time.unitsStyle = .abbreviated
            let now = Date()
            for item in records where (filter.state != .on || item.unread) {
                let detail = [item.body,item.source].compactMap { $0 }.joined(separator:"  ·  ")
                guard query.isEmpty || [item.title,detail,item.kind].contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { continue }
                let live = item.targetState == "live"
                let group = !live ? localized("Source unavailable") : localized(item.unread ? "Unread" : "Read")
                let value: String
                if !live {
                    value = localized(item.targetState == "sessionChanged" ? "Session changed" : "Closed")
                } else if now.timeIntervalSince(item.updatedAt) < 5 {
                    value = localized("Just now")
                } else {
                    value = time.localizedString(for: item.updatedAt, relativeTo: now)
                }
                let name = item.title + (item.repeatCount > 1 ? "  ×\(item.repeatCount)" : "")
                let symbol = item.kind == "waiting" ? "clock" : item.kind == "failed" ? "exclamationmark.triangle" : "checkmark.circle"
                rows.append(Row(id:item.id,group:group,name:name,detail:detail,value:value,symbol:symbol,unread:item.unread,object:nil,canJump:live))
            }
            rows = rows.filter(\.unread) + rows.filter { !$0.unread && $0.group == localized("Read") }
                + rows.filter { $0.group == localized("Source unavailable") }
            mark.isEnabled = rows.contains(where: \.unread)
            let shown = Set(rows.map(\.id))
            clear.isEnabled = records.contains { $0.readAt != nil && shown.contains($0.id) }
        } else {
            mark.title = localized("Edit status")
            clear.title = localized("Clear status")
            if !filtering { statusItems = centerStore.statuses() }
            let priority = ["waiting","failed","warning","running","done","idle"]
            for obj in statusItems {
                let preset = StatusAppearance.presets.first { $0.key == obj.status.lowercased() }
                let caption = preset?.label ?? obj.status
                guard query.isEmpty || [obj.path, obj.status, caption, obj.id].contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { continue }
                let symbol = obj.tabKind.map(SidebarCell.symbol(for:)) ??
                    (obj.type == .workspace ? "square.stack" : "rectangle.on.rectangle")
                // Like Workspace History, distinguish same-named workspaces by their short ID.
                let detail = obj.type == .workspace ? String(obj.id.prefix(9)) + "…" : obj.parentPath
                rows.append(Row(id:obj.id, group:preset?.key ?? obj.status, name:obj.title, detail:detail,
                                value:localized(obj.type.rawValue.capitalized), symbol:symbol, unread:false, object:obj))
            }
            rows.sort {
                let a = priority.firstIndex(of:$0.group) ?? priority.count
                let b = priority.firstIndex(of:$1.group) ?? priority.count
                if a != b { return a < b }
                if $0.group != $1.group { return $0.group < $1.group }
                return ($0.object?.order ?? 0) > ($1.object?.order ?? 0)
            }
        }
        groupCounts.removeAll(keepingCapacity: true)
        for row in rows { groupCounts[row.group, default: 0] += 1 }
        if mode == 1 {
            empty.stringValue = localized(query.isEmpty ? "No statuses yet. Set one in the sidebar or via CLI." : "No matching status")
        } else if !query.isEmpty {
            empty.stringValue = localized("No matching notifications")
        } else {
            empty.stringValue = localized(filter.state == .on ? "No unread notifications" : "No notifications")
        }
        empty.isHidden = !rows.isEmpty
        table.reloadData()
        table.deselectAll(nil)
        // Only an explicit open, search or mode switch may choose a new default.
        // A background refresh must never redirect Return or Delete to a neighbour.
        let index: Int?
        if let prior { index = rows.firstIndex { $0.id == prior } }
        else { index = reset ? rows.indices.first : nil }
        if let index {
            table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
            if reset { table.scrollRowToVisible(index) }
        }
        refreshShortcutHints()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    private func starts(_ index: Int) -> Bool { index == 0 || rows[index-1].group != rows[index].group }
    func tableView(_ tableView:NSTableView, rowViewForRow row:Int) -> NSTableRowView? {
        let view = GlassListRow()
        view.itemHeight = 52
        return view
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { starts(row) ? 74 : 52 }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        let row = rows[index]
        let width = column?.width ?? 480
        let view = SidebarCell(frame:NSRect(x:0,y:0,width:width,height:starts(index) ? 74 : 52))
        func label(_ text:String,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ font:NSFont,_ color:NSColor) -> NSTextField {
            let field = NSTextField(labelWithString:text)
            field.frame = NSRect(x:x,y:y,width:max(0,w),height:18)
            field.font = font
            field.textColor = color
            field.autoresizingMask = [.width]
            field.lineBreakMode = .byTruncatingTail
            view.addSubview(field)
            return field
        }
        if starts(index) {
            let count = groupCounts[row.group, default: 0]
            let preset = mode == 1 ? StatusAppearance.presets.first { $0.key == row.group.lowercased() } : nil
            if mode == 1 {
                let glyph = NSImageView(frame:NSRect(x:10,y:53,width:14,height:14))
                glyph.image = NSImage(systemSymbolName:preset?.symbol ?? "tag",accessibilityDescription:nil)
                glyph.contentTintColor = preset?.color ?? .systemPurple
                view.addSubview(glyph)
            }
            let x: CGFloat = mode == 1 ? 29 : 10
            _ = label((preset?.label ?? row.group) + "   \(count)",x,51,width-x-10,.systemFont(ofSize:11,weight:.semibold),.secondaryLabelColor)
        }
        let icon = NSImageView(frame:NSRect(x:10,y:16,width:20,height:20))
        icon.image = NSImage(systemSymbolName:row.symbol,accessibilityDescription:nil)
        icon.contentTintColor = row.unread ? .controlAccentColor : .secondaryLabelColor
        view.addSubview(icon)
        _ = label(row.name,40,26,width-170,.systemFont(ofSize:13,weight:.semibold),.labelColor)
        _ = label(row.detail,40,6,width-110,.systemFont(ofSize:11),.secondaryLabelColor)
        func action(_ symbol: String, _ title: String, _ selector: Selector, _ offset: CGFloat) -> NSButton {
            let button = NSButton(image:NSImage(systemSymbolName:symbol,accessibilityDescription:title)!,
                                  target:self,action:selector)
            button.identifier = .init(row.id)
            button.isBordered = false
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.frame = NSRect(x:width-34-offset,y:3,width:22,height:22)
            button.autoresizingMask = [.minXMargin]
            view.addSubview(button)
            return button
        }
        var actions: [NSButton] = []
        if row.object != nil {
            actions.append(action("pencil",localized("Edit status"),#selector(editOne(_:)),26))
            actions.append(action("minus.circle",localized("Clear status"),#selector(clearOne(_:)),0))
        } else {
            if row.unread { actions.append(action("checkmark",localized("Mark as read"),#selector(markOne(_:)),26)) }
            actions.append(action("xmark",localized("Remove notification"),#selector(clearOne(_:)),0))
        }
        view.actions = actions
        updateRowHints(view,selected:index == table.selectedRow)
        let value = label(row.value,width-130,26,116,.systemFont(ofSize:11),.secondaryLabelColor)
        value.alignment = .right
        value.autoresizingMask = [.minXMargin]
        view.toolTip = row.object.map { $0.path + "  ·  " + $0.id } ?? row.detail
        return view
    }

    private func row(for sender:NSButton) -> Row? {
        rows.first { $0.id == sender.identifier?.rawValue }
    }

    @objc private func editOne(_ sender:NSButton) {
        if let obj = row(for:sender)?.object { editStatus(obj) }
    }

    @objc private func clearOne(_ sender:NSButton) {
        guard let row = row(for:sender) else { return }
        remove(row)
    }

    private func remove(_ row:Row) {
        if let object = row.object { setStatus(object,"") }
        else { centerStore.clear([row.id]) }
    }

    @objc private func markOne(_ sender:NSButton) {
        guard let row = row(for:sender), row.unread else { return }
        centerStore.read([row.id])
    }

    @objc private func clickedRow() { if table.clickedRow >= 0 { go() } }
    private func go() {
        guard let item = selected else { return }
        let success: Bool
        if let object = item.object {
            var q = CoreRequest("focus")
            q.reference = object.id
            success = NomooCore(windows:centerStore.windows()).perform(q).success
        } else { success = centerStore.jump(item.id) }
        if success { dismiss?() } else { hint.show([], message: localized("Source unavailable")) }
    }

    func menuNeedsUpdate(_ menu:NSMenu) {
        let index = table.clickedRow
        menu.items.first?.representedObject = rows.indices.contains(index) ? rows[index].id : nil
    }

    @objc private func readOne(_ sender:NSMenuItem) {
        guard mode == 0, let id = sender.representedObject as? String else { return }
        centerStore.read([id])
    }

    @objc private func clearRows() {
        if mode == 0 {
            let read = Set(centerStore.records.filter { $0.readAt != nil }.map(\.id))
            centerStore.clear(read.intersection(rows.map(\.id)))
        }
        else if let obj = selected?.object { setStatus(obj,"") }
    }

    @objc private func markRows() {
        if mode == 0 { centerStore.read(Set(rows.filter(\.unread).map(\.id))); return }
        if let obj = selected?.object { editStatus(obj) }
    }

    private func editStatus(_ obj:ActivityCenter.StatusItem) {
        guard !editingStatus else { return }
        let alert = NomooAlert()
        alert.informativeText = obj.path
        alert.messageText = localized("Edit status")
        let field = NSComboBox(frame:NSRect(x:0,y:0,width:260,height:26))
        field.addItems(withObjectValues:StatusAppearance.presets.map(\.key))
        field.stringValue = obj.status
        alert.accessoryView = field
        alert.addButton(withTitle:localized("Save"))
        alert.addCancelButton("Cancel")
        alert.window.initialFirstResponder = field
        editingStatus = true
        guard let window else { editingStatus = false; return }
        alert.beginSheetModal(for:window) { [weak self] response in
            self?.editingStatus = false
            if response == .alertFirstButtonReturn { self?.setStatus(obj,field.stringValue) }
        }
    }

    private func setStatus(_ obj: ActivityCenter.StatusItem, _ value: String) {
        var q = CoreRequest("set")
        q.reference = obj.id
        q.kind = obj.type
        q.status = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = NomooCore(windows:centerStore.windows()).perform(q)
        if !result.success { hint.show([], message: result.message ?? localized("Source unavailable")) }
    }
}

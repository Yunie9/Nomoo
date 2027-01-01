import AppKit

struct SidebarInlineTab: Equatable {
    let id: UUID
    let title: String
    let fullTitle: String
    let status: String?
}

struct SidebarRow: Equatable {
    let workspace: Int
    let id: UUID
    let title: String
    let status: String?
    enum Kind: Equatable { case workspace, desk(expanded: Bool), tab(String) }
    let kind: Kind
    var isWorkspace: Bool { kind == .workspace }
    var isDesk: Bool {
        if case .desk = kind { return true }
        return false
    }
    let unreadCount: Int
    var expanded = true
    var singleTab: SidebarInlineTab?
    var regularTabCount = 0
    var showsRegularTabs = false
    var active = false
    var tabState: SidebarCell.State = .unselected
    var switchKey: String?
    var rootDirectory: URL?
    var originalTitle: String?
    var helpTitle: String { originalTitle ?? title + (rootDirectory.map { " · " + $0.path } ?? "") }
}

struct SidebarSnapshot {
    let rows: [SidebarRow]
    let workspaceRows: Range<Int>?
    let deskRows: Range<Int>?
    let selected: Int?
}

// Each window owns one table controller. AppKit keeps its delegate and targets weak.
@MainActor
final class WorkspaceSidebar: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private unowned let owner: WorkspaceWindow
    let list = SidebarTable()
    let sidebar = NSScrollView()
    private(set) var rows: [SidebarRow] = []
    private var syncingSelection = false
    private var doubleClickTarget: UUID?

    init(owner: WorkspaceWindow) {
        self.owner = owner
        super.init()
        list.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Workspace")))
        list.registerForDraggedTypes([owner.dragType])
        list.setDraggingSourceOperationMask(.move, forLocal: true)
        list.headerView = nil
        list.dataSource = self
        list.delegate = self
        // Source lists bold selected text at draw time even with selection highlighting off.
        list.style = .inset
        list.selectionHighlightStyle = .none
        list.rowHeight = 30
        list.backgroundColor = .clear
        list.floatsGroupRows = false
        list.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        sidebar.drawsBackground = false
        sidebar.borderType = .noBorder
        sidebar.documentView = list
        sidebar.hasVerticalScroller = true
        sidebar.autohidesScrollers = true
        sidebar.setAccessibilityLabel(localized("Workspaces"))
        list.target = self
        list.willClick = { [weak self] index, count in
            guard let self else { return }
            guard count == 1 else { return }
            self.doubleClickTarget = nil
            guard self.rows.indices.contains(index) else { return }
            let row = self.rows[index]
            if row.isWorkspace || row.isDesk || row.id == self.owner.focusedPaneID { self.doubleClickTarget = row.id }
        }
        list.doubleClickBlank = { [weak owner] in
            guard let owner, owner.acceptsTabDrag, let last = owner.state.workspaces.last else { return }
            owner.addChild(to: last.id)
        }
        list.action = #selector(clickSidebarRow)
        list.doubleAction = #selector(doubleClickSidebarRow)
        list.actionsForRow = { [weak self] index in
            guard let self, self.rows.indices.contains(index) else { return nil }
            return self.owner.itemMenu(self.rows[index].id)
        }
    }

    func invalidate() { rows.removeAll() }

    func apply(_ snapshot: SidebarSnapshot, revealSelection: Bool) {
        syncingSelection = true
        defer { syncingSelection = false }
        let previousRows = rows
        rows = snapshot.rows
        if previousRows.count != rows.count ||
            zip(previousRows, rows).contains(where: { $0.isDesk != $1.isDesk || $0.isWorkspace != $1.isWorkspace }) {
            list.reloadData()
        } else {
            var changed = IndexSet()
            for index in rows.indices where rows[index] != previousRows[index] {
                var previous = previousRows[index]
                previous.tabState = rows[index].tabState
                previous.active = rows[index].active
                if previous == rows[index] {
                    // A focus change only changes emphasis and active shortcuts.
                    // Preserve the row, its constraints and mouse tracking.
                    if let cell = list.view(atColumn: 0, row: index, makeIfNecessary: false) as? SidebarCell {
                        if case .tab = previous.kind { cell.styleTab(previous.tabState) }
                        else { styleGroup(cell, item: previous) }
                    }
                } else {
                    changed.insert(index)
                }
            }
            if !changed.isEmpty {
                list.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integer: 0))
            }
        }
        list.highlight(workspace: snapshot.workspaceRows, desk: snapshot.deskRows)
        if let row = snapshot.selected {
            list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if revealSelection { list.scrollRowToVisible(row) }
        }
    }

    func updateHints() {
        // Modifier changes must not rebuild the Desk, reveal a selection or refresh tab strips.
        list.enumerateAvailableRowViews { [self] rowView, index in
            guard rows.indices.contains(index), let key = rows[index].switchKey,
                  let cell = rowView.view(atColumn: 0) as? SidebarCell else { return }
            cell.setShortcutHint(owner.hint(for: key), workspace: rows[index].isWorkspace)
        }
    }

    @objc private func clickSidebarRow() {
        owner.restoreSidebarFocus()
    }

    @objc private func doubleClickSidebarRow() {
        guard rows.indices.contains(list.clickedRow) else { return }
        let item = rows[list.clickedRow]
        guard doubleClickTarget == item.id else { return }
        if case .tab = item.kind {
            owner.renameTab(item.id)
        } else if item.active {
            toggleDisclosure(item)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncingSelection, rows.indices.contains(list.selectedRow) else { return }
        owner.selectSidebarRow(rows[list.selectedRow])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    private func groupSpacing(before row: Int) -> CGFloat {
        guard row > 0 else { return 0 }
        switch rows[row].kind {
        case .workspace: return 16
        case .desk:
            if case .workspace = rows[row - 1].kind { return 0 }
            return SidebarTable.deskGap
        case .tab: return 0
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return tableView.rowHeight }
        switch rows[row].kind {
        case .workspace: return 34 + groupSpacing(before: row)
        case .desk: return 30 + groupSpacing(before: row)
        case .tab: return SidebarTable.tabHeight
        }
    }

    private func styleGroup(_ cell: SidebarCell, item: SidebarRow) {
        cell.styleTab(item.active ? .selected : .unselected, size: item.isDesk ? 12 : 13)
        func setHint(_ button: NSButton, key: String) {
            guard let title = button.accessibilityLabel() else { return }
            button.toolTip = item.active ? NomooShortcuts.tooltip(title, key) : title
        }
        if let toggle = cell.disclosure {
            setHint(toggle, key: item.isDesk ? "toggleDeskDisclosure" : "toggleWorkspace")
        }
        if let badge = cell.singleTabStatusButton { setHint(badge, key: "tabStatus") }
        if let button = cell.regularTabsButton {
            setHint(button, key: "toggleDesk")
            let definition = localized("Each Desk keeps its last focused tab, tabs with a status, and tabs with unread notifications visible.")
            button.toolTip = (button.toolTip ?? "") + "\n" + definition
            button.setAccessibilityHelp(definition)
        }
        for button in cell.actions {
            switch button.action {
            case #selector(editRow(_:)): setHint(button, key: item.isDesk ? "renameDesk" : "renameWorkspace")
            case #selector(closeRow(_:)): setHint(button, key: item.isDesk ? "deleteDesk" : "closeWorkspace")
            case #selector(addChild(_:)): setHint(button, key: item.isDesk ? "newTab" : "newDesk")
            default: break
            }
        }
    }

    private func configureShortcut(_ cell: SidebarCell, for item: SidebarRow) {
        if let help = cell.indicatorHelp {
            cell.toolTip = item.switchKey.map { NomooShortcuts.tooltip(help, $0) } ?? help
            cell.textField?.toolTip = cell.toolTip
        }
        cell.setShortcutHint(owner.hint(for: item.switchKey), workspace: item.isWorkspace)
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        // Keep the stack and constraints when scrolling across large workspaces.
        // Only reuse rows with the same icon, indicators and localized controls.
        var reuseID: NSUserInterfaceItemIdentifier?
        if case .tab(let kind) = item.kind {
            let key = NSUserInterfaceItemIdentifier("tab-\(kind)-\(item.unreadCount)-\(AppLanguage.current)")
            if let cached = tableView.makeView(withIdentifier: key, owner: self) as? SidebarCell,
               let icon = cached.statusIcon {
                cached.textField?.stringValue = item.title
                let id = NSUserInterfaceItemIdentifier(item.id.uuidString)
                icon.identifier = id
                for button in cached.actions { button.identifier = id }
                cached.configureIndicators(status: item.status, unread: item.unreadCount > 0,
                                           title: item.helpTitle, actionButton: icon)
                cached.styleTab(item.tabState)
                configureShortcut(cached, for: item)
                return cached
            }
            reuseID = key
        }
        let cell = SidebarCell()
        cell.identifier = reuseID
        let gap = groupSpacing(before: row)
        if gap > 0, case .workspace = item.kind {
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                line.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                line.centerYAnchor.constraint(equalTo: cell.topAnchor, constant: gap / 2)
            ])
        }
        let symbol: String
        let description: String
        let inset: CGFloat
        let title = NSTextField(labelWithString: item.title)
        title.lineBreakMode = .byTruncatingTail
        switch item.kind {
        case .workspace:
            symbol = item.rootDirectory.map { WorkspaceState.usableDirectory($0) ? "folder" : "folder.badge.questionmark" } ?? "square.stack"
            description = localized("Workspace")
            inset = 21
        case .desk:
            symbol = "rectangle.on.rectangle"
            description = localized("Desk")
            inset = SidebarTable.deskInset
        case .tab(let kind):
            symbol = SidebarCell.symbol(for: kind)
            description = kind
            cell.sidebarTabKind = kind
            inset = SidebarTable.tabInset
        }
        title.setContentHuggingPriority(.init(200), for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        func button(_ symbol: String, _ help: String, _ action: Selector) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help)!,
                                  target: self, action: action)
            button.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
            button.setAccessibilityLabel(help)
            button.toolTip = help
            button.isBordered = false
            button.controlSize = .small
            button.widthAnchor.constraint(equalToConstant: 18).isActive = true
            return button
        }
        func addLeadingControl(_ control: NSButton) {
            control.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(control)
            NSLayoutConstraint.activate([
                control.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset - 21),
                control.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: gap / 2)
            ])
        }
        let rowView = NSStackView()
        rowView.detachesHiddenViews = true
        let close = button("xmark", item.isDesk ? localized("Delete Desk") : localized("Close"), #selector(closeRow(_:)))
        let edit = button("pencil", localized("Rename"), #selector(editRow(_:)))
        var actions = [edit, close]
        let statusIcon = button(symbol, localized("Edit Status"), #selector(editStatus(_:)))
        statusIcon.setAccessibilityLabel(description + " · " + localized("Edit Status"))
        cell.statusIcon = statusIcon
        let isTab = cell.sidebarTabKind != nil
        if isTab {
            cell.tabCloseButton = close
            cell.tabRenameButton = edit
        }
        cell.textField = title
        cell.configureIndicators(status: item.status, unread: (isTab || item.singleTab != nil) && item.unreadCount > 0,
                                 title: item.helpTitle, actionButton: statusIcon)
        rowView.addArrangedSubview(statusIcon)
        rowView.addArrangedSubview(title)
        if let badge = cell.statusBadge, badge !== statusIcon {
            rowView.addArrangedSubview(badge)
            badge.widthAnchor.constraint(equalToConstant: 15).isActive = true
        }
        if let tab = item.singleTab {
            let deskHelp = localized("Desk") + " · " + (statusIcon.toolTip ?? localized("Edit Status"))
            statusIcon.toolTip = deskHelp
            cell.statusBadge?.toolTip = deskHelp
            cell.statusBadge?.setAccessibilityLabel(deskHelp)
            cell.appendSingleTab(id: tab.id, title: tab.title, fullTitle: tab.fullTitle, status: tab.status, to: rowView)
        }
        if let dot = cell.unreadDot {
            rowView.addArrangedSubview(dot)
            dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        } else if item.unreadCount > 0 {
            let count = NSTextField(labelWithString:String(item.unreadCount))
            count.font = .monospacedDigitSystemFont(ofSize:11,weight:.semibold)
            count.textColor = .controlAccentColor
            count.toolTip = localized("Unread") + " · " + count.stringValue
            count.setAccessibilityLabel(count.toolTip)
            rowView.addArrangedSubview(count)
        }
        if isTab {
            let marker = NSBox()
            marker.boxType = .custom
            marker.borderWidth = 0
            marker.cornerRadius = 1.5
            marker.fillColor = .controlAccentColor
            marker.setAccessibilityLabel(localized("Focused Tab"))
            marker.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(marker)
            cell.focusMarker = marker
            NSLayoutConstraint.activate([
                marker.widthAnchor.constraint(equalToConstant: 3),
                marker.heightAnchor.constraint(equalToConstant: 12),
                marker.centerXAnchor.constraint(equalTo: cell.leadingAnchor, constant: SidebarTable.tabInset - 6),
                marker.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        } else {
            let expanded: Bool
            let action: String
            if case .desk(let isOpen) = item.kind {
                expanded = isOpen
                action = localized(expanded ? "Collapse Desk" : "Expand Desk")
            } else {
                expanded = item.expanded
                action = localized(expanded ? "Collapse" : "Expand")
            }
            let toggle = button(expanded ? "chevron.down" : "chevron.right", action, #selector(toggleRow(_:)))
            toggle.heightAnchor.constraint(equalToConstant: 20).isActive = true
            addLeadingControl(toggle)
            cell.disclosure = toggle
            if item.isDesk { actions.append(toggle) }
        }
        if !isTab {
            let plus = button("plus", item.isDesk ? localized("New Tab") : localized("New Desk"), #selector(addChild(_:)))
            actions.append(plus)
            rowView.addArrangedSubview(plus)
        }
        rowView.addArrangedSubview(edit)
        rowView.addArrangedSubview(close)
        cell.actions = actions
        let showCount = item.kind == .desk(expanded: true) && item.regularTabCount > 0
        if item.isDesk && (item.singleTab != nil || showCount || item.unreadCount > 0) {
            let more = button("ellipsis", localized("Desk Actions"), #selector(showDeskActions(_:)))
            more.isHidden = true
            more.alphaValue = 0
            rowView.addArrangedSubview(more)
            cell.moreButton = more
            // Insets, icon, three 18 pt actions, spacing and a short title.
            cell.fullActionsWidth = 146 + (item.status == nil ? 0 : 19)
            if cell.singleTabTitle != nil { cell.fullActionsWidth += 46 }
            if cell.singleTabStatusButton != nil { cell.fullActionsWidth += 19 }
            if item.unreadCount > 0 { cell.fullActionsWidth += 22 }
        }
        if showCount {
            // Keep the target at the trailing edge in both modes and during hover.
            let label = (item.showsRegularTabs ? "−" : "+") + String(item.regularTabCount)
            let count = NSButton(title: label, target: self, action: #selector(toggleRegularTabs(_:)))
            count.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
            let title = localized(item.showsRegularTabs ? "Hide Regular Tabs" : "Show Regular Tabs")
            count.setAccessibilityLabel(title + " · " + String(item.regularTabCount))
            count.isBordered = false
            count.controlSize = .small
            count.attributedTitle = NSAttributedString(string: label, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            count.widthAnchor.constraint(greaterThanOrEqualToConstant: 20).isActive = true
            count.heightAnchor.constraint(equalToConstant: 20).isActive = true
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            cell.regularTabsButton = count
            cell.fullActionsWidth += max(20, count.intrinsicContentSize.width) + 4
            rowView.addArrangedSubview(count)
        }
        rowView.alignment = .centerY
        rowView.spacing = 4
        rowView.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(rowView)
        cell.shortcutStack = rowView
        configureShortcut(cell, for: item)
        switch item.kind {
        case .tab: cell.styleTab(item.tabState)
        case .workspace, .desk: styleGroup(cell, item: item)
        }
        NSLayoutConstraint.activate([
            rowView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset),
            rowView.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            rowView.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: gap / 2)
        ])
        return cell
    }

    private func sidebarItem(_ sender: NSButton) -> SidebarRow? {
        rows.first { $0.id.uuidString == sender.identifier?.rawValue }
    }

    @objc private func toggleRow(_ sender: NSButton) {
        guard let item = sidebarItem(sender) else { return }
        toggleDisclosure(item)
    }

    private func toggleDisclosure(_ item: SidebarRow) {
        if item.isDesk { owner.toggleDesk(item.id, .disclosure) }
        else { owner.toggleBranch(item.id) }
    }

    @objc private func toggleRegularTabs(_ sender: NSButton) {
        guard let item = sidebarItem(sender), item.isDesk else { return }
        owner.toggleDesk(item.id, .regularTabs)
    }

    @objc private func showDeskActions(_ sender: NSButton) {
        guard let item = sidebarItem(sender) else { return }
        owner.itemMenu(item.id)?.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc private func editRow(_ sender: NSButton) {
        if let item = sidebarItem(sender) { owner.renameTab(item.id) }
    }

    @objc private func addChild(_ sender: NSButton) {
        guard let item = sidebarItem(sender) else { return }
        owner.addChild(to:item.id)
    }

    @objc private func editStatus(_ sender: NSButton) {
        // A single Desk row may contain separate Desk and Tab status buttons.
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
        owner.showStatus(id, from: sender)
    }

    @objc private func closeRow(_ sender: NSButton) {
        guard let item = sidebarItem(sender) else { return }
        owner.closeItem(item.id)
    }

    struct Reorder {
        enum Move {
            case workspace(from: Int, to: Int)
            case desk(id: UUID, workspace: UUID, index: Int)
        }
        let move: Move
        let insertion: Int
        var onHeading = false
    }

    func apply(_ drop: Reorder) -> Bool {
        switch drop.move {
        case let .workspace(from, to):
            owner.reorderWorkspace(from: from, to: to)
            return true
        case let .desk(id, workspace, index):
            return owner.moveDesk(id, to: workspace, at: index)
        }
    }

    // AppKit passes the adjusted insertion row back to acceptDrop. Resolve
    // both preview and commit from the pointer, including expanded children.
    private func reorder(_ info: NSDraggingInfo) -> Reorder? {
        guard info.draggingSource as? NSTableView === list,
              let raw = info.draggingPasteboard.string(forType: owner.dragType), let id = UUID(uuidString: raw) else { return nil }
        let point = list.convert(info.draggingLocation, from: nil)
        if list.isBelowRows(point) { return reorder(id, row: rows.count - 1, after: true) }
        let row = list.row(at: point)
        guard rows.indices.contains(row) else { return nil }
        let rect = list.rect(ofRow: row)
        return reorder(id, row: row, after: point.y >= rect.midY + groupSpacing(before: row) / 2)
    }

    func reorder(_ id: UUID, row: Int, after: Bool) -> Reorder? {
        guard rows.indices.contains(row), owner.acceptsTabDrag else { return nil }
        let w = rows[row].workspace
        let workspaces = owner.state.workspaces
        guard workspaces.indices.contains(w) else { return nil }

        // Discount the source only when it belongs to the destination list.
        func position(source: Int?, group: Int, header: Int, end: Int, move: (Int) -> Reorder.Move) -> Reorder? {
            let below = row > header || after
            var index = group + (below ? 1 : 0)
            if let source, source < index { index -= 1 }
            guard source != index else { return nil }
            return Reorder(move: move(index), insertion: below ? end : header)
        }
        if let source = workspaces.firstIndex(where: { $0.id == id }) {
            guard let header = rows[...row].lastIndex(where: { $0.isWorkspace }) else { return nil }
            let end = rows[(row + 1)...].firstIndex { $0.isWorkspace } ?? rows.count
            return position(source: source, group: w, header: header, end: end) { .workspace(from: source, to: $0) }
        }
        let desks = workspaces[w].desks
        let source = desks.firstIndex(where: { $0.id == id })
        guard source != nil || workspaces.contains(where: { $0.desks.contains(where: { $0.id == id }) }) else { return nil }
        if rows[row].isWorkspace {
            guard source == nil else { return nil }
            return Reorder(move: .desk(id: id, workspace: workspaces[w].id, index: desks.count),
                           insertion: row, onHeading: true)
        }
        guard let header = rows[...row].lastIndex(where: { $0.isDesk }),
              let target = desks.firstIndex(where: { $0.id == rows[header].id }) else { return nil }
        let end = rows[(row + 1)...].firstIndex { $0.isWorkspace || $0.isDesk } ?? rows.count
        return position(source: source, group: target, header: header, end: end) {
            .desk(id: id, workspace: workspaces[w].id, index: $0)
        }
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) { owner.tabDrag(true) }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) { owner.tabDrag(false) }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard rows.indices.contains(row) else { return nil }
        let id = rows[row].id
        let item = NSPasteboardItem()
        item.setString(id.uuidString, forType: owner.dragType)
        return item
    }

    enum TabDrop: Equatable {
        case newDesk
        case existing(row: Int, target: UUID)
    }

    func tabDrop(_ source: UUID, at point: NSPoint) -> TabDrop? {
        if list.isBelowRows(point) {
            return owner.canDetachTab(source) ? .newDesk : nil
        }
        let row = list.row(at: point)
        guard let target = tabTarget(for: source, row: row) else { return nil }
        return .existing(row: row, target: target)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        if let source = owner.dragSource(info) {
            let drop = tabDrop(source, at: list.convert(info.draggingLocation, from: nil))
            list.showNewDeskDrop = drop == .newDesk
            switch drop {
            case .newDesk: tableView.setDropRow(rows.count, dropOperation: .above)
            case let .existing(index, _): tableView.setDropRow(index, dropOperation: .on)
            case nil: return []
            }
        } else if let drop = reorder(info) {
            tableView.setDropRow(drop.insertion, dropOperation: drop.onHeading ? .on : .above)
        } else { return [] }
        return .move
    }

    func tabTarget(for source: UUID, row: Int) -> UUID? {
        guard rows.indices.contains(row), owner.acceptsTabDrag else { return nil }
        let item = rows[row]
        guard owner.state.workspaces.indices.contains(item.workspace) else { return nil }
        let workspace = owner.state.workspaces[item.workspace]
        if case .tab = item.kind {
            guard let desk = workspace.desks.first(where: { $0.layout.tab(item.id) != nil }),
                  desk.layout.containing(item.id)?.tabs.contains(where: { $0.id == source }) == false else { return nil }
            return item.id
        }
        let desk = item.isWorkspace ? workspace.selectedDesk : item.id
        guard let destination = workspace.desks.first(where: { $0.id == desk }),
              destination.layout.tab(source) == nil else { return nil }
        return destination.focus
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        list.showNewDeskDrop = false
        if let source = owner.dragSource(info) {
            switch tabDrop(source, at: list.convert(info.draggingLocation, from: nil)) {
            case .newDesk: return owner.detachTabToNewDesk(source)
            case let .existing(_, target):
                return owner.move(source, beside: target, axis: .sideBySide, merge: true, dragging: true)
            case nil: return false
            }
        }
        guard let drop = reorder(info) else { return false }
        return apply(drop)
    }
}

import AppKit

struct ShiftGesture {
    private var down = false
    private var started = 0.0
    private var released: Double?
    mutating func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.shift,.control,.command,.option,.function])
        guard event.type == .flagsChanged, [56,60].contains(event.keyCode) else {
            self = ShiftGesture()
            return false
        }
        if flags == .shift && !down {
            down = true
            started = event.timestamp
        } else if flags.isEmpty && down && event.timestamp - started < 0.32 {
            down = false
            if let released, event.timestamp - released < 0.35 {
                self = ShiftGesture()
                return true
            }
            released = event.timestamp
        } else { self = ShiftGesture() }
        return false
    }
}

struct NavigationPoint {
    let id: UUID
    var file: URL?
    var offset: Int?
    var source = true
}

struct NavigationTrail {
    var current: NavigationPoint?
    private var previous = [NavigationPoint]()
    private var next = [NavigationPoint]()
    var lastEdit: NavigationPoint?
    var recent = [URL]()
    var restoring = false

    mutating func visit(_ point: NavigationPoint, leaving: Int?, jump: Bool = false) {
        guard jump || current?.id != point.id else { return }
        if var old = current, !restoring {
            old.offset = leaving
            previous.append(old)
            if previous.count > 100 { previous.removeFirst() }
            next.removeAll()
        }
        current = point
        if let url = point.file {
            recent.removeAll { $0 == url }
            recent.insert(url, at: 0)
            if recent.count > 80 { recent.removeLast() }
        }
    }

    // A conflict copy keeps the live tab identity. Back/Forward and Last
    // Edit must keep pointing to that copy even after the tab closes.
    mutating func savedCopy(_ url: URL, for id: UUID) {
        if current?.id == id { current?.file = url }
        if lastEdit?.id == id { lastEdit?.file = url }
        for i in previous.indices where previous[i].id == id { previous[i].file = url }
        for i in next.indices where next[i].id == id { next[i].file = url }
        recent.removeAll { $0 == url }
        recent.insert(url, at: 0)
        if recent.count > 80 { recent.removeLast() }
    }

    mutating func filesChanged(_ change: FileListChange) {
        func update(_ point: NavigationPoint) -> NavigationPoint? {
            guard let file = point.file else { return point }
            guard let url = change.updated(file) else { return nil }
            var copy = point
            copy.file = url
            return copy
        }
        current = current.flatMap(update)
        previous = previous.compactMap(update)
        next = next.compactMap(update)
        lastEdit = lastEdit.flatMap(update)
        recent = recent.compactMap(change.updated)
    }

    mutating func pop(forward: Bool) -> NavigationPoint? {
        forward ? next.popLast() : previous.popLast()
    }

    mutating func push(_ point: NavigationPoint, forward: Bool) {
        if forward { previous.append(point) } else { next.append(point) }
    }
}

private final class PickerTable: NSTableView {
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:
            if let sheet = window { sheet.sheetParent?.endSheet(sheet) }
        case 36, 76:
            if let doubleAction { sendAction(doubleAction, to:target) }
        default: super.keyDown(with:event)
        }
    }
}

@MainActor
private final class PickerSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let panel = AuxiliaryPanel(contentRect: NSRect(x:0,y:0,width:590,height:384),
                                styleMask:[.titled,.fullSizeContentView], backing:.buffered, defer:false)
    private let field = NSSearchField(frame:NSRect(x:16,y:330,width:558,height:32))
    private let table = PickerTable()
    private let hints = ShortcutHint()
    private let status = NSTextField(labelWithString:"")
    private weak var source: PickerSource?

    init(placeholder: String, singleClick: Bool = false) {
        super.init()
        WindowGlass.install(in:panel)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        table.setAccessibilityLabel(placeholder)
        field.delegate = self
        field.sendsWholeSearchString = true
        let scroll = NSScrollView(frame:NSRect(x:12,y:34,width:566,height:286))
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        table.headerView = nil
        table.style = .inset
        table.rowHeight = singleClick ? 30 : 29
        table.backgroundColor = .clear
        let column = NSTableColumn(identifier:.init("result"))
        column.width = scroll.contentSize.width - 32
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(accept)
        if singleClick { table.action = #selector(click) }
        scroll.documentView = table
        status.frame = NSRect(x:20,y:10,width:550,height:20)
        status.font = .systemFont(ofSize:11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        for view in [field,scroll,status,hints] { panel.contentView?.addSubview(view) }
    }

    func show(in window: NSWindow, source: PickerSource, completion: @escaping () -> Void) {
        self.source = source
        window.beginSheet(panel) { _ in
            // AppKit still reports an attached sheet during the endSheet callback.
            // Let it detach and return focus before routing a command or opening another sheet.
            DispatchQueue.main.async { completion() }
        }
        panel.makeFirstResponder(field)
        source.filter(field.stringValue)
    }

    func refresh(status text: String) {
        table.reloadData()
        if table.numberOfRows > 0 { select(0) }
        status.stringValue = text
        let choices: [ShortcutHint.Item] = table.numberOfRows > 0
            ? [.init("↑↓","Select"), .init("↩", "Run")] : []
        hints.show(choices + [.init("Esc","Close")])
        let width = min(550, hints.preferredWidth)
        hints.frame = NSRect(x:570-width,y:8,width:width,height:22)
        status.frame.size.width = max(0, 536 - width)
    }

    func refilter() { source?.filter(field.stringValue) }

    private func select(_ index:Int) {
        guard (0..<table.numberOfRows).contains(index) else { return }
        table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
        table.scrollRowToVisible(index)
    }

    func numberOfRows(in tableView:NSTableView) -> Int { source?.resultCount ?? 0 }
    func tableView(_ tableView:NSTableView, rowViewForRow row:Int) -> NSTableRowView? { GlassListRow() }

    func tableView(_ tableView:NSTableView, viewFor tableColumn:NSTableColumn?, row:Int) -> NSView? {
        source?.view(at:row)
    }

    func controlTextDidChange(_ obj:Notification) { refilter() }
    func control(_ control:NSControl, textView:NSTextView, doCommandBy command:Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1)
        case #selector(NSResponder.insertNewline(_:)): accept()
        case #selector(NSResponder.cancelOperation(_:)): panel.sheetParent?.endSheet(panel)
        default: return false
        }
        return true
    }
    @objc private func click() {
        if table.clickedRow >= 0 { accept() }
    }

    @objc private func accept() {
        guard (0..<table.numberOfRows).contains(table.selectedRow), let owner = panel.sheetParent else { return }
        source?.choose(at:table.selectedRow)
        owner.endSheet(panel)
    }
}

@MainActor
private protocol PickerSource: AnyObject {
    var resultCount: Int { get }
    func filter(_ query: String)
    func view(at index: Int) -> NSView
    func choose(at index: Int)
}

@MainActor
final class CommandPicker: PickerSource {
    struct Item {
        let id: String
        let title: String
        let section: String
        let shortcut: String
    }

    private let sheet = PickerSheet(placeholder:localized("Search commands…"), singleClick:true)
    private let items: [Item]
    private var matches = [Item]()
    private var selection: String?

    init(items: [Item]) { self.items = items }

    func show(in window: NSWindow, completion: @escaping (String?) -> Void) {
        let focus = WindowFocus(window)
        sheet.show(in:window, source:self) { [self] in
            focus.restore()
            completion(selection)
        }
    }

    fileprivate var resultCount: Int { matches.count }
    fileprivate func choose(at index: Int) { selection = matches[index].id }

    fileprivate func filter(_ query: String) {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace })
        matches = words.isEmpty ? items : items.filter { item in
            let search = [item.title, item.section, item.id, item.shortcut, NomooShortcuts.titles[item.id] ?? "",
                          NomooShortcuts.current[item.id] ?? ""].joined(separator:" ").lowercased()
            return words.allSatisfy { search.contains($0) }
        }
        sheet.refresh(status:matches.isEmpty ? localized("No matching commands") : "")
    }

    fileprivate func view(at index: Int) -> NSView {
        let item = matches[index]
        let row = NSTableCellView()
        let label = NSMutableAttributedString(string:item.title, attributes:[.font:NSFont.systemFont(ofSize:13,weight:.medium)])
        label.append(NSAttributedString(string:"   "+item.section, attributes:[
            .foregroundColor:NSColor.secondaryLabelColor, .font:NSFont.systemFont(ofSize:11)]))
        let title = NSTextField(labelWithAttributedString:label)
        title.lineBreakMode = .byTruncatingTail
        let keys = NSTextField(labelWithString:item.shortcut)
        keys.font = .systemFont(ofSize:12, weight:.medium)
        keys.setContentCompressionResistancePriority(.required, for:.horizontal)
        for field in [title,keys] {
            field.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(field)
            field.centerYAnchor.constraint(equalTo:row.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo:row.leadingAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo:keys.leadingAnchor,constant:-10),
            keys.trailingAnchor.constraint(equalTo:row.trailingAnchor)
        ])
        row.toolTip = [item.title, item.section, item.shortcut].filter { !$0.isEmpty }.joined(separator:"  ·  ")
        return row
    }
}

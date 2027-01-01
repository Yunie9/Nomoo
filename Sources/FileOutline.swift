import AppKit
import UniformTypeIdentifiers

@MainActor
final class FileOutline: NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Entry: NSObject {
        let url: URL?
        let title: String
        let isDirectory: Bool
        var children: [Entry]?
        var loading = false

        init(url: URL? = nil, title: String, isDirectory: Bool = false) {
            self.url = url
            self.title = title
            self.isDirectory = isDirectory
        }
    }

    private struct ListingEntry: Sendable {
        let url: URL
        let title: String
        let isDirectory: Bool
    }

    private(set) var root: URL
    private(set) var showingResults = false

    var query = ""
    var projectRoots = [URL]()
    private var revealTarget: URL?
    private var resultFiles = [URL]()
    private var resultEntries = [Int:Entry]()
    var selectedURLs: [URL] {
        selectedRowIndexes.compactMap { (item(atRow: $0) as? Entry)?.url }
    }
    var selectedURL: URL? { numberOfSelectedRows == 1 ? (item(atRow: selectedRow) as? Entry)?.url : nil }
    var onRename: ((URL) -> Void)?
    var onTrash: (([URL]) -> Void)?

    func reveal(_ file: URL) {
        revealTarget = file
        advanceReveal()
    }

    private func advanceReveal() {
        guard !showingResults, let file = revealTarget else { return }
        var parent = rootEntry
        while let children = parent.children {
            guard let entry = children.first(where: { child in
                guard let url = child.url else { return false }
                return file.path == url.path || (child.isDirectory && file.path.hasPrefix(url.path + "/"))
            }) else { revealTarget = nil; return }
            if entry.url?.path == file.path {
                revealTarget = nil
                let index = row(forItem:entry)
                if index >= 0 {
                    selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
                    scrollRowToVisible(index)
                }
                return
            }
            expandItem(entry)
            parent = entry
        }
    }

    func reloadDirectory() {
        showingResults = true
        display(root,matches:nil,message:"")
    }

    func display(_ directory: URL, matches: [URL]?, message: String) {
        if matches == nil && !showingResults && root == directory {
            load(rootEntry)
            return
        }
        revealTarget = nil
        resultEntries.removeAll()
        resultFiles = matches ?? []
        root = directory
        showingResults = matches != nil
        rootEntry = Entry(url:directory, title:directory.lastPathComponent, isDirectory:true)
        restoringSelection = true
        deselectAll(nil)
        hasFolders = false
        hasItems = false
        if let matches {
            hasItems = !matches.isEmpty
            rootEntry.children = matches.isEmpty ? [Entry(title:message)] : []
        } else { load(rootEntry) }
        reloadData()
        restoringSelection = false
        if hasItems { selectRowIndexes(IndexSet(integer:0), byExtendingSelection:false); scrollRowToVisible(0) }
        else { onSelection?() }
        onListingChanged?()
    }

    func moveSelection(_ delta: Int) {
        let index = selectedRow + delta
        guard index >= 0, index < numberOfRows, (item(atRow:index) as? Entry)?.url != nil else { return }
        selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
        scrollRowToVisible(index)
    }
    var onListingChanged: (() -> Void)?
    private(set) var hasItems = false
    private(set) var hasFolders = false
    var selectedFile: URL? {
        guard numberOfSelectedRows == 1, let entry = item(atRow: selectedRow) as? Entry, !entry.isDirectory else { return nil }
        return entry.url?.standardizedFileURL
    }
    var onSelection: (() -> Void)?
    var onOpen: ((URL) -> Void)?
    private var rootEntry: Entry
    private let loadingEntry = Entry(title: localized("Loading…"))

    init(root: URL, loadImmediately: Bool = true) {
        self.root = root
        rootEntry = Entry(url: root, title: root.lastPathComponent, isDirectory: true)
        super.init(frame: .zero)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Name"))
        addTableColumn(column)
        outlineTableColumn = column
        headerView = nil
        allowsMultipleSelection = true
        rowSizeStyle = .medium
        style = .inset
        indentationPerLevel = 14
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        dataSource = self
        delegate = self
        target = self
        doubleAction = #selector(openSelected)
        setAccessibilityLabel(localized("Workspace files"))
        if loadImmediately { load(rootEntry) }
    }

    required init?(coder: NSCoder) { nil }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil && !resultFiles.isEmpty { return resultFiles.count }
        let parent = (item as? Entry) ?? rootEntry
        return parent.children?.count ?? (parent.isDirectory ? 1 : 0)
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let parent = (item as? Entry) ?? rootEntry
        if item == nil && resultFiles.indices.contains(index) {
            if let cached = resultEntries[index] { return cached }
            let entry = Entry(url:resultFiles[index],title:"")
            resultEntries[index] = entry
            return entry
        }
        return parent.children?[index] ?? loadingEntry
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Entry)?.isDirectory == true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? Entry)?.url != nil
    }

    private final class ResultCell: NSTableCellView {
        let directory = NSTextField(labelWithString: "")
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        showingResults && (item as? Entry)?.url != nil ? 39 : outlineView.rowHeight
    }

    private func highlighted(_ text: String, size: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let label = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size), .paragraphStyle: style
        ])
        for word in query.split(whereSeparator: \.isWhitespace).prefix(8) {
            let range = (text as NSString).range(of: String(word), options: .caseInsensitive)
            if range.location != NSNotFound {
                label.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: size), range: range)
            }
        }
        return label
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let entry = item as? Entry else { return nil }
        let result = showingResults && entry.url != nil
        let id = NSUserInterfaceItemIdentifier(result ? "file-result" : "file-title")
        let cell: NSTableCellView
        if let reused = makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = result ? ResultCell() : NSTableCellView()
            cell.identifier = id
            let icon = NSImageView()
            let label = NSTextField(labelWithString: "")
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            for view in [icon, label] {
                view.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(view)
            }
            cell.imageView = icon
            cell.textField = label
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                icon.widthAnchor.constraint(equalToConstant: 18),
                icon.heightAnchor.constraint(equalToConstant: 18),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: result ? -8 : 0)
            ])
            if let cell = cell as? ResultCell {
                let directory = cell.directory
                directory.translatesAutoresizingMaskIntoConstraints = false
                directory.maximumNumberOfLines = 1
                directory.lineBreakMode = .byTruncatingMiddle
                directory.textColor = .secondaryLabelColor
                directory.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                cell.addSubview(directory)
                NSLayoutConstraint.activate([
                    directory.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                    directory.trailingAnchor.constraint(equalTo: label.trailingAnchor),
                    directory.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: 9)
                ])
            }
        }
        if let cell = cell as? ResultCell, let file = entry.url {
            let path = file.deletingLastPathComponent().path
            let base = projectRoots.first { path == $0.path || path.hasPrefix($0.path + "/") }
            let prefix = (base?.deletingLastPathComponent() ?? root).path + "/"
            let detail = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            cell.textField?.attributedStringValue = highlighted(file.lastPathComponent, size: 13)
            cell.directory.attributedStringValue = highlighted(path == root.path ? root.lastPathComponent : detail, size: 11)
        } else { cell.textField?.stringValue = entry.title }
        cell.textField?.textColor = entry.url == nil ? .secondaryLabelColor : .labelColor
        cell.imageView?.image = entry.url.map { NSWorkspace.shared.icon(for: entry.isDirectory ? .folder :
            (UTType(filenameExtension: $0.pathExtension) ?? .data)) }
        cell.toolTip = entry.url?.path
        return cell
    }

    private var restoringSelection = false

    func restoreSelection(_ url: URL?) {
        restoringSelection = true
        defer { restoringSelection = false }
        if let url, let row = (0..<numberOfRows).first(where: { (item(atRow: $0) as? Entry)?.url == url }) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            deselectAll(nil)
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !restoringSelection else { return }
        onSelection?()
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        if let entry = notification.userInfo?["NSObject"] as? Entry { load(entry) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0, (item(atRow: index) as? Entry)?.url != nil else { return nil }
        if !selectedRowIndexes.contains(index) {
            selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: localized(title), action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }
        add("Rename", "pencil", #selector(renameSelection)).isEnabled = numberOfSelectedRows == 1
        menu.addItem(.separator())
        _ = add("Copy File Name", "doc.on.doc", #selector(copyNames))
        _ = add("Copy File Path", "link", #selector(copyPaths))
        menu.addItem(.separator())
        _ = add("Move to Trash", "trash", #selector(trashSelection))
        return menu
    }

    func copySelection(paths: Bool, to pasteboard: NSPasteboard) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(urls.map { paths ? $0.path : $0.lastPathComponent }.joined(separator: "\n"), forType: .string)
    }

    @objc private func copyNames() { copySelection(paths: false, to: .general) }
    @objc private func copyPaths() { copySelection(paths: true, to: .general) }
    @objc private func renameSelection() {
        if let url = selectedURL { onRename?(url) }
    }
    @objc private func trashSelection() {
        if numberOfSelectedRows > 0 { onTrash?(selectedURLs) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if flags == .command && event.keyCode == 51 {
                if !event.isARepeat { trashSelection() }
                return true
            }
            if flags == [.command, .option] && event.charactersIgnoringModifiers?.lowercased() == "c" {
                copyPaths()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            openSelected()
        } else {
            super.keyDown(with: event)
        }
    }

    @objc func openSelected() {
        guard numberOfSelectedRows == 1, let entry = item(atRow: selectedRow) as? Entry, let url = entry.url else { return }
        if entry.isDirectory {
            if isItemExpanded(entry) { collapseItem(entry) }
            else { expandItem(entry) }
        } else {
            onOpen?(url)
        }
    }

    private func load(_ entry: Entry) {
        guard !entry.loading, entry.children == nil, let url = entry.url else { return }
        entry.loading = true
        Task { [weak self, weak entry] in
            let result = await Task.detached(priority: .userInitiated) { Result { try Self.list(url) } }.value
            guard let self, let entry else { return }
            entry.loading = false
            switch result {
            case .success(let files):
                entry.children = files.map { Entry(url: $0.url, title: $0.title, isDirectory: $0.isDirectory) }
            case .failure(let error):
                entry.children = [Entry(title: error.localizedDescription)]
            }
            if entry === self.rootEntry {
                self.hasItems = entry.children?.first?.url != nil
                self.hasFolders = entry.children?.first?.isDirectory == true
                self.reloadData()
                self.onListingChanged?()
            }
            else { self.reloadItem(entry, reloadChildren: true) }
            self.advanceReveal()
        }
    }

    private nonisolated static func list(_ url: URL) throws -> [ListingEntry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        let urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))
        return urls.map { file in
            let values = try? file.resourceValues(forKeys: keys)
            let canExpand = values?.isDirectory == true && values?.isSymbolicLink != true && values?.isPackage != true
            return ListingEntry(url: file.standardizedFileURL, title: file.lastPathComponent, isDirectory: canExpand)
        }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}

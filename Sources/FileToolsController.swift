import AppKit
import Quartz
import UniformTypeIdentifiers

@MainActor
protocol FileOperationHost: AnyObject {
    var openFileURLs: [URL] { get }
    func filesChanged(_ change: FileListChange, excluding source: FileToolsController)
}

final class FileDetailsView: NSView {
    struct Info: Sendable {
        let folder: Bool
        let size: Int?
        let created: Date?
        let modified: Date?

        init(_ url: URL) {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .creationDateKey,
                                                            .contentModificationDateKey])
            folder = values?.isDirectory ?? url.hasDirectoryPath
            size = folder ? nil : values?.fileSize
            created = values?.creationDate
            modified = values?.contentModificationDate
        }
    }

    let url: URL

    init(url: URL, info: Info) {
        self.url = url
        super.init(frame: .zero)
        let type: UTType = info.folder ? .folder : (UTType(filenameExtension: url.pathExtension) ?? .data)
        let icon = NSImageView(image: NSWorkspace.shared.icon(for: type))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        let name = NSTextField(labelWithString: url.lastPathComponent)
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        name.alignment = .center
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.toolTip = name.stringValue

        let grid = NSGridView()
        grid.columnSpacing = 12
        grid.rowSpacing = 9
        func row(_ key: String, _ text: String) {
            let label = NSTextField(labelWithString: key)
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 12)
            let value = NSTextField(labelWithString: text)
            value.font = .systemFont(ofSize: 12)
            value.isSelectable = true
            value.lineBreakMode = .byTruncatingMiddle
            value.toolTip = text
            value.setContentHuggingPriority(.defaultLow, for: .horizontal)
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            grid.addRow(with: [label, value])
        }
        row(localized("Kind"), info.folder ? localized("Folder") : type.localizedDescription ?? localized("File"))
        if let size = info.size {
            row(localized("Size"), ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        if let created = info.created { row(localized("Created"), created.formatted(date: .abbreviated, time: .shortened)) }
        if let modified = info.modified { row(localized("Modified"), modified.formatted(date: .abbreviated, time: .shortened)) }
        row(localized("Path"), url.path)
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 76
        grid.column(at: 1).xPlacement = .fill
        for view in [icon, name, grid] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let preferredWidth = grid.widthAnchor.constraint(equalToConstant: 380)
        preferredWidth.priority = .defaultHigh
        let spacing = icon.topAnchor.constraint(equalTo: topAnchor, constant: 32)
        spacing.priority = .defaultLow
        let iconSize = icon.heightAnchor.constraint(equalToConstant: 64)
        iconSize.priority = .defaultHigh
        let bottom = grid.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8)
        bottom.priority = .init(900)
        NSLayoutConstraint.activate([
            spacing, iconSize, bottom, icon.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor), icon.widthAnchor.constraint(equalTo: icon.heightAnchor),
            name.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 8),
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 20),
            grid.centerXAnchor.constraint(equalTo: centerXAnchor),
            preferredWidth,
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16)
        ])
    }

    required init?(coder: NSCoder) { nil }
}

final class FilesTabView: NSView {
    let controller = FileToolsController(includeOtherApps: false)
    var load: (() -> Void)?

    override func layout() {
        super.layout()
        controller.adaptDetails(to: bounds.width)
    }

    func setPresented(_ visible: Bool) {
        if visible, let load {
            self.load = nil
            load()
        }
        controller.setPresented(visible)
    }
}

@MainActor
final class FileToolsController: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
    private var browser: FileSearchModel?
    var openInTab: ((URL, FileSearchModel, URL?) -> Bool)?
    private weak var embedded: NSView?
    private var hostWindow: NSWindow? { panel ?? embedded?.window }
    var responder: NSView? { browser?.searchField }
    var directory: URL? { browser?.activeRoot }
    private var presented = true

    @objc private func promote() {
        guard let browser, let outline, !resolvingEdits, canCloseWithoutPrompt(),
              openInTab?(browser.activeRoot ?? outline.root, browser.forTab(), outline.selectedFile) == true else { return }
        skipFocusRestore = true
        panel?.close()
    }

    func setPresented(_ visible: Bool) {
        presented = visible
        preview?.setPresented(visible)
        pane?.setPresented(visible)
    }

    func disposeTab() {
        clearTree()
        clearFile()
    }

    private var sidebar: NSView?
    private var refreshBrowserControls: (() -> Void)?
    private var detailsHidden = false
    private static let minimumWidthForDetails: CGFloat = 600
    private var narrow = false
    private var hidesDetails: Bool { narrow || detailsHidden }
    private weak var detailsToggle: NSButton?

    func windowDidResize(_ notification: Notification) {
        if let panel { adaptDetails(to: panel.contentLayoutRect.width) }
    }

    func adaptDetails(to width: CGFloat) {
        guard width > 0, let toggle = detailsToggle else { return }
        let compact = width < Self.minimumWidthForDetails
        guard narrow != compact else { return }
        narrow = compact
        toggle.isHidden = compact
        updateDetailsVisibility()
    }

    private var dividerRatio: CGFloat = 0.305
    private var history = [URL]()
    private var preferences: UserDefaults?
    private var pendingReveal: URL?

    private func remember(_ directory:URL) {
        history.removeAll { $0.path == directory.path }
        history.insert(directory,at:0)
        history = Array(history.prefix(6))
        browser?.recentDirectories = history
    }

    private func chooseFolder() {
        guard let panel = hostWindow, panel.attachedSheet == nil else { return }
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.directoryURL = browser?.activeRoot
        dialog.beginSheetModal(for:panel) { [weak self] response in
            if response == .OK, let url = dialog.url { self?.browser?.navigate(url) }
        }
    }

    private func goToFolder() {
        guard let panel = hostWindow, panel.attachedSheet == nil, let browser else { return }
        let alert = NomooAlert()
        alert.messageText = localized("Go to Folder…")
        let field = NSTextField(frame:NSRect(x:0,y:0,width:360,height:24))
        field.stringValue = browser.activeRoot?.path ?? NSHomeDirectory()
        alert.accessoryView = field
        alert.addButton(withTitle:localized("Open"))
        alert.addCancelButton("Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for:panel) { [weak self,weak browser] response in
            guard response == .alertFirstButtonReturn, let browser else { return }
            let path = (field.stringValue as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath:path,isDirectory:true,relativeTo:browser.activeRoot).standardizedFileURL
            guard !path.isEmpty, WorkspaceState.usableDirectory(url) else { self?.chooseFolder(); return }
            browser.navigate(url)
        }
    }

    private var changingFiles = false

    private func confirmChange(_ urls: [URL], rename: Bool) {
        guard !changingFiles, !resolvingEdits, let window = hostWindow, window.attachedSheet == nil,
              let outline, let first = urls.first, urls.allSatisfy(\.isLocalFileLocation) else { return }
        let alert = NomooAlert()
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        if rename {
            alert.messageText = localized("Rename")
            field.stringValue = first.lastPathComponent
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: localized("Rename"))
        } else {
            alert.messageText = localized("Move to Trash")
            let names = urls.prefix(5).map(\.path).joined(separator: "\n")
            alert.informativeText = localized("%ld items selected", urls.count) + "\n" + names + (urls.count > 5 ? "\n…" : "")
            alert.addButton(withTitle: localized("Move to Trash")).hasDestructiveAction = true
        }
        alert.addCancelButton("Cancel")
        alert.beginSheetModal(for: window) { [weak self, weak outline] response in
            guard response == .alertFirstButtonReturn, let self, let outline, self.outline === outline else { return }
            let name = rename ? field.stringValue : nil
            guard name != first.lastPathComponent else { return }
            applyChange(urls, name: name)
        }
        if rename, let editor = field.currentEditor() {
            let stem = first.hasDirectoryPath ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
            editor.selectedRange = NSRange(location: 0, length: stem.utf16.count)
        }
    }

    private func applyChange(_ urls: [URL], name: String?) {
        let hosts = NSApp.windows.compactMap { $0.delegate as? FileOperationHost }
        let change = FileListChange(urls)
        if hosts.contains(where: { $0.openFileURLs.contains { change.updated($0) == nil } }) {
            let alert = NomooAlert()
            alert.messageText = localized("Close open files in the selection first.")
            if let window = hostWindow { alert.beginSheetModal(for: window) }
            return
        }
        changingFiles = true
        Task { [weak original = browser] in
            let (completed, error) = await Task.detached(priority: .userInitiated) {
                var moved = [URL]()
                do {
                    if let name {
                        let target = try FileListChange.rename(urls[0], to: name)
                        return (FileListChange(urls, renamed: target), nil as Error?)
                    }
                    for url in FileListChange.topLevel(urls) {
                        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                        moved.append(url)
                    }
                    return (FileListChange(moved), nil as Error?)
                } catch { return (FileListChange(moved), error) }
            }.value
            changingFiles = false
            if !completed.removed.isEmpty {
                for host in hosts { host.filesChanged(completed, excluding: self) }
                filesChanged(completed, reveal: browser === original)
            }
            if let error, let window = hostWindow, window.attachedSheet == nil {
                await NomooAlert.reporting(error).beginSheetModal(for: window)
            }
        }
    }

    func filesChanged(_ change: FileListChange, reveal: Bool = false) {
        history = history.compactMap(change.updated)
        guard let browser, let outline, openDocumentURL == nil else { return }
        browser.recentDirectories = history
        let oldRoot = outline.root
        let selected = reveal ? change.renamed : outline.selectedURL.flatMap(change.updated)
        if browser.filesChanged(change), !outline.showingResults {
            if outline.root == oldRoot { outline.reloadDirectory() }
            if let selected { outline.reveal(selected) }
        }
    }

    private func revealFile() {
        guard let browser, let file = outline?.selectedFile ?? currentURL else { return }
        browser.searchField.stringValue = ""
        pendingReveal = file
        let base = ([browser.activeRoot].compactMap { $0 } + browser.projects)
            .first { file.path.hasPrefix($0.path + "/") } ?? file.deletingLastPathComponent()
        browser.navigate(base)
        hostWindow?.makeFirstResponder(outline)
    }

    @objc private func expandSearch() { browser?.expandSearch() }
    @objc private func selectFolder() { chooseFolder() }
    @objc private func upFolder() { browser?.parentDirectory() }

    private func saveLayout() {
        guard let panel, let sidebar, let split, split.bounds.width > 0 else { return }
        if !hidesDetails { dividerRatio = min(0.75,max(0.2,sidebar.frame.width / split.bounds.width)) }
        preferences?.set(["hidden":detailsHidden,"width":panel.frame.width,"height":panel.frame.height,
                          "ratio":dividerRatio,"folders":history.map(\.path)],forKey:"FilesPanelState")
    }

    private func restoreDivider(_ split:NSSplitView) {
        guard !hidesDetails else { return }
        split.setPosition(max(180,min(split.bounds.width-280,split.bounds.width*dividerRatio)),ofDividerAt:0)
    }
    @objc private func toggleDetails(_ button: NSButton) {
        guard !narrow, currentURL == nil || detailsURL != nil else { return }
        saveLayout()
        detailsHidden.toggle()
        button.state = detailsHidden ? .off : .on
        updateDetailsVisibility()
    }

    private func updateDetailsVisibility() {
        guard let split, let detail = split.arrangedSubviews.last, let outline,
              currentURL == nil || detailsURL != nil, detail.isHidden != hidesDetails else { return }
        split.setHoldingPriority(hidesDetails ? .defaultLow : .defaultHigh, forSubviewAt: 0)
        detail.isHidden = hidesDetails
        split.adjustSubviews()
        restoreDivider(split)
        showSelection(in: outline)
    }

    private var detailsURL: URL?
    private var detailsTask: Task<Void,Never>?
    private var acceptFile: ((URL,Int?,Bool) -> Void)?

    func controlTextDidChange(_ notification: Notification) {
        browser?.refreshResults()
    }

    func control(_ control:NSControl, textView:NSTextView, doCommandBy command:Selector) -> Bool {
        guard !textView.hasMarkedText(), let outline else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)): outline.moveSelection(1)
        case #selector(NSResponder.moveUp(_:)): outline.moveSelection(-1)
        case #selector(NSResponder.insertNewline(_:)): outline.openSelected()
        default: return false
        }
        return true
    }

    private func accept(_ url: URL, external: Bool = false) {
        guard let handler = acceptFile else { return }
        let line = browser?.line
        if embedded != nil {
            handler(url, line, external)
            return
        }
        closeIfAllowed { [weak self] closed in
            guard let self, closed else { return }
            remember(url.deletingLastPathComponent())
            handler(url, line, external)
        }
    }

    private weak var parent: NSWindow?
    private weak var previousResponder: NSResponder?
    private let outsideClick = OutsideClickDismissal()
    private var panel: NSPanel?
    private var split: NSSplitView?
    private var outline: FileOutline?
    private var body: NSView?
    private var titleLabel: NSTextField?
    var contentStyle = ContentStyle() {
        didSet { pane?.contentStyle = contentStyle }
    }
    private var pane: DocumentPane?
    private var loading: DeferredFile?
    var openReference: ((URL, Int?, Bool) -> Void)?
    private var preview: SystemFilePreview?
    private var currentURL: URL?
    private var resolvingEdits = false
    // An outside click reaches the parent window while the editor may
    // still be flushing. Attach its navigation once, to that same close.
    private var dismissingOutside = false
    private var navigationAfterDismissal: ((Bool) -> Void)?
    private var skipFocusRestore = false
    private weak var openButton: NSButton?
    private let hints = ShortcutHint()
    private var jumpButton: NSButton?
    private var externalMenu: FileOpenControl?

    var isKeyPanel: Bool { panel?.isKeyWindow == true }
    // Miniaturizing the parent hides its child without closing the document.
    var isOpen: Bool { panel != nil }
    var isVisible: Bool { panel?.isVisible == true }

    var openDocumentURL: URL? { detailsURL == nil ? currentURL : nil }
    var hasUnsavedEdits: Bool { pane?.dirty == true || pane?.isSaving == true }

    func canHandleShortcut(_ id: String) -> Bool {
        pane?.canHandleShortcut(id) ?? externalMenu?.canHandleShortcut(id) ?? false
    }

    @discardableResult
    func handleShortcut(_ id: String) -> Bool {
        guard !resolvingEdits else { return true }
        if let browser, let outline {
            switch id {
            case "quickFileKey": hostWindow?.makeFirstResponder(browser.searchField)
            case "filesParent": browser.parentDirectory()
            case "filesFolder": goToFolder()
            case "filesRefresh":
                if !outline.showingResults { outline.reloadDirectory() }
                browser.refresh()
            case "filesEnter":
                if let url = outline.selectedFile { accept(url) }
                else if let folder = outline.selectedURL { browser.navigate(folder) }
            case "filesExternal":
                if let url = outline.selectedFile { accept(url,external:true) }
            case "filesReveal": revealFile()
            default: return pane?.handleShortcut(id) ?? externalMenu?.handleShortcut(id) ?? false
            }
            return true
        }
        return pane?.handleShortcut(id) ?? externalMenu?.handleShortcut(id) ?? false
    }

    func showTree(root: URL, in parent: NSWindow, picker: FileSearchModel? = nil,
                  focusSearch: Bool = false, reveal:URL? = nil, accept: @escaping (URL, Int?, Bool) -> Void) {
        guard root.isLocalFileLocation else { return }
        let root = root.standardizedFileURL
        let sourceResponder = parent.firstResponder
        resolveEdits { [weak self, weak parent, weak sourceResponder] allowed in
            guard let self, let parent, allowed, embedded != nil || ensurePanel(in: parent), let split else { return }
            clearFile()
            clearTree()
            let browser = picker ?? FileSearchModel(recent:[],root:root,exactRoot:true)
            if picker == nil { browser.configureScope(fixed:nil,terminals:[],files:[]) }
            self.browser = browser
            pendingReveal = reveal
            browser.recentDirectories = history
            browser.remember = { [weak self] in self?.remember($0) }
            browser.chooseFolder = { [weak self] in self?.chooseFolder() }
            browser.revealSelection = { [weak self] in self?.revealFile() }
            acceptFile = accept
            // Wait for the first result. Recents and search don't need a tree
            // listing, and resolution may pick a different directory entirely.
            let outline = FileOutline(root: root, loadImmediately: false)
            outline.onRename = { [weak self] in self?.confirmChange([$0], rename: true) }
            outline.onTrash = { [weak self] in self?.confirmChange($0, rename: false) }
            outline.onListingChanged = { [weak self] in self?.refreshNavigationHints() }
            outline.onSelection = { [weak self, weak outline] in
                guard let self, let outline, self.outline === outline else { return }
                showSelection(in: outline)
            }
            outline.onOpen = { [weak self, weak outline] url in
                guard let self, let outline, self.outline === outline, !resolvingEdits else { return }
                self.accept(url)
            }
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 280, height: 560))
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            outline.backgroundColor = .clear
            scroll.documentView = outline
            scroll.borderType = .noBorder
            self.outline = outline
            let column = NSView(frame:scroll.frame)
            sidebar = column
            let field = browser.searchField
            field.delegate = self
            let toggle = NSButton(image:NSImage(systemSymbolName:"sidebar.right",accessibilityDescription:localized("Show File Details"))!,target:self,action:#selector(toggleDetails))
            detailsToggle = toggle
            narrow = (embedded?.bounds.width ?? panel?.contentLayoutRect.width ?? split.bounds.width) < Self.minimumWidthForDetails
            toggle.isHidden = narrow
            toggle.bezelStyle = .inline
            toggle.state = detailsHidden ? .off : .on
            let row = NSStackView(views:[field,toggle])
            let openTab = NSButton()
            if openInTab != nil {
                openTab.target = self
                openTab.action = #selector(promote)
                openTab.bezelStyle = .inline
                row.addArrangedSubview(openTab)
            }
            row.orientation = .horizontal
            row.spacing = 5
            field.setContentHuggingPriority(.defaultLow,for:.horizontal)
            let up = NSButton(image:NSImage(systemSymbolName:"arrow.up",accessibilityDescription:localized("Parent Folder"))!,target:self,action:#selector(upFolder))
            up.bezelStyle = .inline
            let scopeRow = NSStackView(views:[up,browser.scopeButton])
            scopeRow.orientation = .horizontal
            browser.scopeButton.setContentHuggingPriority(.defaultLow,for:.horizontal)
            browser.scopeButton.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let partial = NSTextField(labelWithString:"")
            partial.font = .systemFont(ofSize:11)
            partial.textColor = .secondaryLabelColor
            let expand = NSButton(title:"",target:self,action:#selector(expandSearch))
            let choose = NSButton(title:"",target:self,action:#selector(selectFolder))
            refreshBrowserControls = { [weak browser] in
                guard let browser else { return }
                let label = localized("Open in Tab")
                openTab.image = NSImage(systemSymbolName:"rectangle.badge.plus",accessibilityDescription:label)
                openTab.toolTip = label
                openTab.setAccessibilityLabel(label)
                toggle.toolTip = localized("Show File Details")
                toggle.setAccessibilityLabel(toggle.toolTip)
                up.toolTip = NomooShortcuts.tooltip(localized("Parent Folder"), "filesParent")
                up.setAccessibilityLabel(localized("Parent Folder"))
                partial.stringValue = localized("Partial results")
                partial.toolTip = localized("Search includes dotfiles and skips version control metadata, packages, symbolic links and common dependency, cache and build folders. Up to 20,000 files.")
                let multi = browser.projects.count > 1 && !browser.allProjects
                expand.title = localized(multi ? "All Workspace Projects" : "Parent Folder")
                choose.title = localized("Choose Folder…")
            }
            refreshBrowserControls?()
            for button in [expand,choose] { button.controlSize = .small }
            let stack = NSStackView(views:[scopeRow,row,partial,expand,choose])
            stack.orientation = .vertical
            stack.alignment = .width
            stack.spacing = 5
            stack.detachesHiddenViews = true
            for view in [stack,scroll] {
                column.addSubview(view)
                view.translatesAutoresizingMaskIntoConstraints = false
            }
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo:column.topAnchor,constant:6),
                stack.leadingAnchor.constraint(equalTo:column.leadingAnchor,constant:10),
                stack.trailingAnchor.constraint(equalTo:column.trailingAnchor,constant:-10),
                scroll.topAnchor.constraint(equalTo:stack.bottomAnchor,constant:6),
                scroll.leadingAnchor.constraint(equalTo:column.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo:column.trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo:column.bottomAnchor)
            ])
            let minimum = column.widthAnchor.constraint(greaterThanOrEqualToConstant:180)
            if embedded != nil { minimum.priority = .defaultHigh }
            minimum.isActive = true
            split.arrangedSubviews.last?.isHidden = hidesDetails
            split.insertArrangedSubview(column, at: 0)
            split.setHoldingPriority(hidesDetails ? .defaultLow : .defaultHigh, forSubviewAt: 0)
            split.adjustSubviews()
            restoreDivider(split)
            outline.sizeLastColumnToFit()
            clearFile()
            browser.browse { [weak self, weak outline, weak browser] directory, matches, message in
                guard let self, let browser, let outline else { return }
                let empty = matches?.isEmpty == true && message == localized("No matching files")
                up.isEnabled = directory != nil && directory?.path != "/"
                partial.isHidden = !browser.partial || matches == nil
                let multi = browser.projects.count > 1 && !browser.allProjects
                expand.title = localized(multi ? "All Workspace Projects" : "Parent Folder")
                expand.isHidden = !empty || (!multi && !up.isEnabled)
                choose.isHidden = !empty
                let text = browser.searchField.stringValue
                outline.query = FileReference.splitLocation(text)?.name ?? text
                outline.projectRoots = browser.allProjects ? browser.projects : []
                outline.display(directory ?? root,matches:matches,message:message)
                if empty && !hidesDetails && currentURL == nil {
                    let scope = browser.allProjects ? localized("All Workspace Projects") :
                        (directory.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? localized("Recent Files"))
                    showMessage(localized("Search Scope") + " · " + scope)
                }
                if matches == nil, let file = pendingReveal {
                    pendingReveal = nil
                    outline.reveal(file)
                }
                refreshNavigationHints()
            }
            if embedded != nil { return }
            guard let panel else { return }
            previousResponder = sourceResponder
            panel.makeKeyAndOrderFront(nil)
            if focusSearch { panel.makeFirstResponder(browser.searchField) }
            else { panel.makeFirstResponder(outline) }
        }
    }

    private func showSelection(in outline: FileOutline) {
        guard !resolvingEdits else { return }
        resolveEdits { [weak self, weak outline] allowed in
            guard let self, let outline, self.outline === outline else { return }
            guard allowed else { outline.restoreSelection(currentURL); return }
            clearFile()
            split?.arrangedSubviews.last?.isHidden = hidesDetails
            guard !hidesDetails else { return }
            if outline.numberOfSelectedRows > 1 {
                showMessage(localized("%ld items selected", outline.numberOfSelectedRows))
                return
            }
            guard let url = outline.selectedURL else { return }
            detailsURL = url
            titleLabel?.stringValue = localized("File Details")
            titleLabel?.isHidden = false
            currentURL = outline.selectedFile
            updateControls()
            // Coalesce arrow-key navigation and keep filesystem work off the UI thread.
            detailsTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(75))
                guard !Task.isCancelled else { return }
                let info = await Task.detached(priority: .userInitiated) { FileDetailsView.Info(url) }.value
                guard !Task.isCancelled, let self, detailsURL == url else { return }
                installBody(FileDetailsView(url: url, info: info))
            }
        }
    }

    /// Returns whether the request was accepted. Replacement can still be
    /// cancelled when the current editor confirms pending changes.
    @discardableResult
    func showFile(_ url: URL, line: Int? = nil, in parent: NSWindow) -> Bool {
        guard !resolvingEdits, panel?.attachedSheet == nil, url.isLocalFileLocation else { return false }
        detailsTask?.cancel()
        let sourceResponder = parent.firstResponder
        if self.parent === parent, currentURL == url.standardizedFileURL, let pane {
            previousResponder = sourceResponder
            if let line { goToLine(line) }
            panel?.makeKeyAndOrderFront(nil)
            hostWindow?.makeFirstResponder(pane.responder)
            return true
        }
        resolveEdits { [weak self, weak parent, weak sourceResponder] allowed in
            guard let self, let parent, allowed, ensurePanel(in: parent), let panel else { return }
            previousResponder = sourceResponder
            split?.arrangedSubviews.last?.isHidden = false
            openDocument(url, line: line)
            panel.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func canCloseWithoutPrompt() -> Bool {
        guard !resolvingEdits, panel?.attachedSheet == nil else { return false }
        guard let pane else { return true }
        return !pane.editing && !pane.dirty && !pane.isSaving && pane.draftIsCurrent
    }

    @discardableResult
    func closeIfClean() -> Bool {
        guard canCloseWithoutPrompt() else { return false }
        panel?.close()
        return true
    }

    /// Synchronous callers can only proceed if the panel closed immediately.
    @discardableResult
    func closeIfAllowed() -> Bool {
        guard let panel else { return true }
        closeIfAllowed { _ in }
        return self.panel !== panel
    }

    func closeForNavigation(_ completion: @escaping (Bool) -> Void) {
        guard dismissingOutside else { closeIfAllowed(completion: completion); return }
        guard navigationAfterDismissal == nil, panel?.attachedSheet == nil else { completion(false); return }
        navigationAfterDismissal = completion
    }

    func closeIfAllowed(completion: @escaping (Bool) -> Void) {
        guard let panel else { completion(true); return }
        let outside = outsideClick.isDismissing
        resolveEdits { [weak self, weak panel] allowed in
            guard let self, let panel, self.panel === panel, allowed else { completion(false); return }
            skipFocusRestore = outside
            panel.close()
            completion(self.panel == nil)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === panel else { return false }
        if canCloseWithoutPrompt() { return true }
        closeIfAllowed { _ in }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel, notification.object as? NSPanel === panel else { return }
        let parent = parent
        saveLayout()
        outsideClick.stop()
        let shouldRestore = !skipFocusRestore && (panel.isKeyWindow || NSApp.keyWindow == nil || NSApp.keyWindow === parent)
        skipFocusRestore = false
        let responder = previousResponder as? NSView
        parent?.removeChildWindow(panel)
        clearFile()
        clearTree()
        hints.removeFromSuperview()
        panel.contentView = nil
        split = nil
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: body)
        body = nil
        titleLabel = nil
        jumpButton = nil
        externalMenu = nil
        compactToolbar = false
        self.panel = nil
        self.parent = nil
        previousResponder = nil

        if shouldRestore, parent?.isVisible == true, parent?.attachedSheet == nil {
            parent?.makeKey()
            if responder?.window === parent, responder?.isHiddenOrHasHiddenAncestor == false {
                parent?.makeFirstResponder(responder)
            }
        }
    }

    private func ensurePanel(in parent: NSWindow) -> Bool {
        if panel != nil, self.parent === parent { return true }
        // The caller has already asked the outgoing document for permission.
        panel?.close()

        let panel = AuxiliaryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 580),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.title = localized("Files")
        panel.minSize = NSSize(width: 540, height: 280)
        if let saved = preferences?.dictionary(forKey:"FilesPanelState"),
           let width = saved["width"] as? Double, let height = saved["height"] as? Double {
            let screen = parent.screen?.visibleFrame.size ?? NSSize(width:920,height:580)
            panel.setContentSize(NSSize(width:min(screen.width,max(540,width)),height:min(screen.height,max(280,height))))
        }
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.delegate = self
        panel.shortcut = { [weak self] id in self?.handleShortcut(id) ?? false }
        let region = parent.screen?.visibleFrame ?? parent.frame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: max(region.minX, min(parent.frame.midX - size.width / 2, region.maxX - size.width)),
            y: max(region.minY, min(parent.frame.midY - size.height / 2, region.maxY - size.height))
        ))

        guard let content = panel.contentView else { return false }
        WindowGlass.install(in:panel)
        self.parent = parent
        previousResponder = parent.firstResponder
        self.panel = panel
        panel.focusChanged = { [weak self] in self?.refreshNavigationHints() }
        install(in: content)
        parent.addChildWindow(panel, ordered: .above)
        outsideClick.start(panel, includeOtherApps: includeOtherApps) { [weak self] in
            guard let self, !resolvingEdits else { return }
            dismissingOutside = true
            closeIfAllowed { [weak self] allowed in
                guard let self else { return }
                dismissingOutside = false
                let action = navigationAfterDismissal
                navigationAfterDismissal = nil
                action?(allowed)
            }
        }
        return true
    }

    func embed(in content: NSView, parent: NSWindow) {
        embedded = content
        self.parent = parent
        content.clipsToBounds = true
        install(in: content)
    }

    private func install(in content: NSView) {
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(split)
        content.addSubview(hints)
        hints.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo:content.safeAreaLayoutGuide.topAnchor),
            split.bottomAnchor.constraint(equalTo:hints.topAnchor, constant:-5),
            hints.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-7),
            hints.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),
            hints.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-16),
            hints.heightAnchor.constraint(equalToConstant:22),
            split.leadingAnchor.constraint(equalTo:content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo:content.trailingAnchor)
        ])
        content.layoutSubtreeIfNeeded()

        let detail = NSView()
        split.addArrangedSubview(detail)
        let title = NSTextField(labelWithString: localized("Select a file"))
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let jump = NSButton(title:localized("Go to Line"),target:self,action:#selector(askForLine))
        jump.controlSize = .small
        let external = FileOpenControl()
        external.prepare = { [weak self] send in
            if let file = self?.currentURL { send(file, nil) }
        }
        let open = NSButton(title: localized("Open to the Side"), target: self, action: #selector(openSelectedTab))
        openButton = open
        let toolbar = NSStackView(views: [title, jump, external, open])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 6
        toolbar.detachesHiddenViews = true
        let body = NSView()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        body.translatesAutoresizingMaskIntoConstraints = false
        detail.addSubview(toolbar)
        detail.addSubview(body)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: detail.topAnchor, constant: 8),
            toolbar.leadingAnchor.constraint(equalTo: detail.leadingAnchor, constant: 10),
            toolbar.trailingAnchor.constraint(equalTo: detail.trailingAnchor, constant: -10),
            body.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            body.bottomAnchor.constraint(equalTo: detail.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
        ])

        self.split = split
        self.body = body
        body.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(resizeToolbar),
                                                name: NSView.frameDidChangeNotification, object: body)
        self.titleLabel = title
        jumpButton = jump
        refreshKeys()
        externalMenu = external
        updateControls()
    }

    private let includeOtherApps: Bool

    init(includeOtherApps: Bool = true) {
        self.includeOtherApps = includeOtherApps
        if includeOtherApps && !CommandLine.arguments.contains("--test-state-and-socket") {
            preferences = .standard
            let saved = preferences?.dictionary(forKey:"FilesPanelState")
            detailsHidden = saved?["hidden"] as? Bool ?? false
            dividerRatio = saved?["ratio"] as? Double ?? 0.305
            history = (saved?["folders"] as? [String] ?? []).prefix(6).map { URL(fileURLWithPath:$0,isDirectory:true) }
        }
        super.init()
        NotificationCenter.default.addObserver(self,selector:#selector(refreshKeys),name:NomooShortcuts.changed,object:nil)
    }

    private var compactToolbar = false

    @objc private func resizeToolbar() {
        guard let detail = body, detail.bounds.width > 0 else { return }
        let compact = detail.bounds.width < 370
        guard compact != compactToolbar else { return }
        compactToolbar = compact
        refreshKeys()
    }

    @objc private func refreshKeys() {
        refreshBrowserControls?()
        guard let jumpButton else { return }
        jumpButton.toolTip = NomooShortcuts.tooltip(jumpButton.title, "panelLine")
        if compactToolbar {
            jumpButton.image = NSImage(systemSymbolName: "number", accessibilityDescription: jumpButton.title)
            jumpButton.imagePosition = .imageOnly
        } else {
            ShortcutHint.decorate(jumpButton, keys: [ShortcutHint.Item.binding("panelLine", "Go to Line")?.key ?? ""])
        }
        refreshNavigationHints()
    }

    private func refreshNavigationHints() {
        guard let panel = hostWindow else { return }
        let browsing = outline != nil && (panel.firstResponder === outline ||
            (browser?.searchField.currentEditor() != nil && panel.firstResponder === browser?.searchField.currentEditor()))
        let opens = browsing && outline?.selectedFile != nil
        if let button = openButton {
            button.toolTip = localized("Open to the Side") + (opens ? " (↩)" : "")
            if compactToolbar {
                if button.imagePosition != .imageOnly {
                    button.image = NSImage(systemSymbolName: "rectangle.righthalf.inset.filled", accessibilityDescription: button.title)
                    button.imagePosition = .imageOnly
                }
            } else if button.imagePosition == .imageOnly || (button.image != nil) != opens {
                ShortcutHint.decorate(button, keys: opens ? ["↩"] : [])
            }
        }
        if browsing {
            hints.show([outline?.hasItems == true ? .init("↑↓", "Select") : nil,
                        outline?.hasFolders == true ? .init("←→", "Expand/Collapse") : nil,
                        opens ? .init("↩", "Open to the Side") : nil, opens ? .binding("filesExternal","Open Externally") : nil, embedded == nil ? .init("Esc", "Close") : .binding("closeFocusedItem", "Close"),
                        .binding("filesParent","Parent Folder"), .binding("filesFolder","Go to Folder…"), .binding("filesRefresh","Refresh Files")])
        } else {
            hints.show([.binding("closeFocusedItem", "Close"),
                        pane == nil ? nil : .binding("panelLine", "Go to Line")])
        }
    }

    @objc private func openSelectedTab() {
        if let url = currentURL { accept(url) }
    }

    private func openDocument(_ url: URL, line: Int?) {
        guard let body, url.isLocalFileLocation else { return }
        let url = url.standardizedFileURL
        clearFile()
        setFileTitle(url)
        let placeholder = DeferredFile(file: url, frame: body.bounds)
        loading = placeholder
        installBody(placeholder)
        hostWindow?.makeFirstResponder(placeholder)
        placeholder.load { [weak self, weak placeholder] result in
            guard let self, let placeholder, self.loading === placeholder else { return }
            self.loading = nil
            self.finishOpen(url, line: line, result: result, focus: self.panel?.firstResponder === placeholder)
        }
    }

    private func finishOpen(_ url: URL, line: Int?, result: Result<FileDocument, Error>, focus: Bool) {
        guard let body else { return }
        do {
            if let view = SystemFilePreview(file: url, result: result, frame: body.bounds) {
                preview = view
                installBody(view)
                view.setPresented(presented)
                updateControls()
                return
            }
            let document = try result.get()
            let host = MonacoHost(container: body)
            let reader = DocumentPane(document: document, frame: body.bounds, host: host,
                                      isMarkdown: ["md","markdown","mdown"].contains(url.pathExtension.lowercased()), line: line)
            pane = reader
            reader.contentStyle = contentStyle
            reader.onChange = { [weak self] in self?.updateControls() }
            reader.onSavedCopy = { [weak self, weak reader] copy in
                guard let self, let reader, pane === reader else { return }
                self.setFileTitle(copy.url)
            }
            reader.openReference = { [weak self, weak reader] link, external in
                guard let self, let reader, pane === reader,
                      let target = FileReference.destination(link, relativeTo: reader.fileURL.deletingLastPathComponent()) else { return }
                if let openReference { openReference(target.url, target.line, external) }
                else if embedded == nil, target.url.isFileURL, let parent { showFile(target.url, line: target.line, in: parent) }
            }
            installBody(reader)
            hostWindow?.contentView?.layoutSubtreeIfNeeded()
            reader.setPresented(presented)
            if focus { hostWindow?.makeFirstResponder(reader.responder) }
        } catch {
            showMessage(error.localizedDescription)
        }
        updateControls()
    }

    private func setFileTitle(_ url: URL) {
        currentURL = url
        titleLabel?.isHidden = false
        titleLabel?.stringValue = url.lastPathComponent
        titleLabel?.toolTip = url.path
        panel?.title = url.lastPathComponent
        updateControls()
    }

    private func showMessage(_ message: String) {
        let label = NSTextField(wrappingLabelWithString: message)
        label.alignment = .center
        label.setContentHuggingPriority(.defaultLow,for:.horizontal)
        label.textColor = .secondaryLabelColor
        let container = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -12),
        ])
        installBody(container)
    }

    private func installBody(_ view: NSView) {
        guard let body else { return }
        body.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: body.topAnchor),
            view.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: body.trailingAnchor),
        ])
    }

    private func clearFile() {
        detailsTask?.cancel()
        detailsTask = nil
        detailsURL = nil
        loading?.cancel()
        loading = nil
        preview?.setPresented(false)
        preview = nil
        pane?.closeDocument()
        pane = nil
        body?.subviews.forEach { $0.removeFromSuperview() }
        currentURL = nil
        titleLabel?.stringValue = localized("Select a file")
        titleLabel?.toolTip = nil
        if let outline {
            panel?.title = outline.root.lastPathComponent
            titleLabel?.isHidden = true
            if !hidesDetails && outline.numberOfSelectedRows == 0 { showMessage(localized("Select a file or folder to see details")) }
        } else {
            panel?.title = localized("Files")
        }
        updateControls()
    }

    private func clearTree() {
        detailsToggle = nil
        browser?.stop()
        browser = nil
        refreshBrowserControls = nil
        acceptFile = nil
        if let split, let sidebar {
            split.removeArrangedSubview(sidebar)
            sidebar.removeFromSuperview()
        }
        sidebar = nil
        outline = nil
    }

    func refreshLanguage() {
        guard panel != nil || embedded != nil else { return }
        jumpButton?.title = localized("Go to Line")
        refreshKeys()
        pane?.refreshLanguage()
        browser?.refreshLanguage()
        outline?.setAccessibilityLabel(localized("Workspace files"))
        externalMenu?.refreshLanguage()
        if let outline, detailsURL != nil || outline.numberOfSelectedRows > 1 {
            showSelection(in: outline)
        } else if currentURL == nil {
            clearFile()
            titleLabel?.stringValue = localized("Select a file")
            // Re-render an empty search message without resetting the selected file.
            if let outline, outline.showingResults, !outline.hasItems { browser?.refreshResults() }
        }
        updateControls()
    }

    private func updateControls() {
        openButton?.title = localized("Open to the Side")
        refreshNavigationHints()
        openButton?.isHidden = currentURL == nil || outline == nil
        jumpButton?.isHidden = pane == nil
        externalMenu?.file = pane == nil ? currentURL : nil
        externalMenu?.isHidden = currentURL == nil || pane != nil
        panel?.isDocumentEdited = hasUnsavedEdits
    }

    @objc private func askForLine() {
        _ = pane?.handleShortcut("panelLine")
    }

    private func goToLine(_ line: Int) {
        guard let pane, line > 0 else { return }
        pane.showSource(line: line)
        hostWindow?.makeFirstResponder(pane.responder)
    }

    // File details can close synchronously. An editor must first
    // acknowledge any text still in WebKit. Only one action owns that reply.
    private func resolveEdits(_ completion: @escaping (Bool) -> Void) {
        guard !resolvingEdits, panel?.attachedSheet == nil else { completion(false); return }
        guard let pane, let panel else { completion(true); return }
        if canCloseWithoutPrompt() { completion(true); return }
        resolvingEdits = true
        if !panel.isVisible {
            if parent?.isMiniaturized == true { parent?.deminiaturize(nil) }
            else if parent?.isVisible == false { parent?.orderFront(nil) }
            panel.makeKeyAndOrderFront(nil)
        }
        let waitingForSave = pane.isSaving
        func finish(_ approved: Bool) {
            resolvingEdits = false
            completion(approved && self.pane === pane && self.panel === panel && !pane.isSaving)
        }
        FileEditorInput.drain([pane]) { [self] drained in
            guard self.pane === pane, self.panel === panel else { finish(false); return }
            guard drained, pane.draftIsCurrent else {
                // A cancelled conflict or a failed write has already had its own sheet.
                if !waitingForSave { FileEditorInput.reportFailure(in: panel) }
                finish(false)
                return
            }
            guard panel.attachedSheet == nil else { finish(false); return }
            pane.allowClose(in: panel, finish)
        }
    }
}

import AppKit

@MainActor
final class WorkspaceWindow: NSObject, NSWindowDelegate, FileOperationHost {
    let window: NSWindow
    private(set) var state: WindowState
    private let engine: TerminalEngine
    private let socketPath: String?
    private let historyStore: WorkspaceStore?
    private let shellCommand: String?
    var titleUpdated: (() -> Void)?
    var statusChanged: ((UUID) -> Void)?
    var didEnter: ((UUID) -> Void)?
    weak var fileBrowser: FileToolsController?
    var activityCenter: ActivityCenter?
    var showActivity: (() -> Void)?
    var showSettings: (() -> Void)?
    var showHistory: (() -> Void)?
    var showCommands: (() -> Void)?
    var showShortcutSettings: (() -> Void)?
    var sendNotice: ((UUID) -> Void)?
    var markRead: ((UUID) -> Void)?
    @objc private func openHistory() { showHistory?() }
    @objc private func openSettings() { showSettings?() }

    private func configureFooter() {
        root.activity.title = localized("Activity")
        for (button, symbol, title, action) in [
            (root.history, "clock.arrow.circlepath", localized("Workspace History"), #selector(openHistory)),
            (root.settings, "gearshape", localized("Settings…"), #selector(openSettings))
        ] {
            button.target = self
            button.action = action
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(title)
            button.image = NSImage(systemSymbolName:symbol, accessibilityDescription:title)
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
        }
    }
    @objc private func openActivity() { showActivity?() }

    func syncActivity(_ ids: Set<UUID>, count: Int) {
        var relevant = Set<UUID>()
        if !ids.isEmpty {
            for workspace in state.workspaces {
                for desk in workspace.desks {
                    desk.layout.forEachPane { pane in
                        for tab in pane.tabs where ids.contains(tab.id) { relevant.insert(tab.id) }
                    }
                }
            }
        }
        let title = localized("Activity") + (count == 0 ? "" : "   " + String(count))
        if root.activity.title != title {
            root.activity.title = title
            if !hintModifiers.isEmpty { root.needsLayout = true }
        }
        if relevant != unread {
            unread = relevant
            if !maintainingFocus { renderNavigation(revealSelection:false) }
        }
    }

    private func consumeUnread(_ id: UUID) {
        guard unread.contains(id) else { return }
        if let didEnter { didEnter(id) } else { unread.remove(id) }
    }

    var didChange: (() -> Void)?
    var checkpointWindow: ((_ final: Bool, _ done: @escaping (Bool) -> Void) -> Void)?
    var commitWindowClose: ((_ interactive: Bool, _ review: @escaping WorkspacePersistence.Review,
                             _ done: @escaping (Bool) -> Void) -> Void)?
    var didClose: (() -> Void)?
    var allowClose: (() -> Bool)?
    var openReference: ((URL, Int?, NSWindow, Bool) -> Void)?
    private var terminals: [UUID: TerminalView] = [:]
    private var readers: [UUID: NSView] = [:]
    private var resolvedFiles: [UUID: String] = [:]
    private var editedTabs = Set<UUID>()

    private func readerResponder(_ id: UUID) -> NSView? {
        if let activity = readers[id] as? ActivityView { return activity.search }
        if let files = readers[id] as? FilesTabView { return files.controller.responder }
        if let preview = readers[id] as? FilePreview { return preview }
        if let deferred = readers[id] as? DeferredFile { return deferred }
        return (readers[id] as? DocumentPane)?.responder
    }

    private var collapsed = Set<UUID>()
    private var selectedBranch: UUID?
    private(set) var archived: [UUID: WorkspaceState] = [:]
    var discardHistory: ((UUID) -> Void)?
    var checkpointArchive: ((WorkspaceState, @escaping WorkspaceCheckpoints.WriteCompletion) -> Void)?
    var layoutCommitInProgress: () -> Bool = { false }
    var persistArchive: ((WindowState, WindowState, WorkspaceState, @escaping WorkspaceCheckpoints.WriteCompletion) -> Void)?
    var didCommitLayout: (() -> Void)?
    private lazy var navigation = WorkspaceSidebar(owner: self)
    let dragType = NSPasteboard.PasteboardType("dev.nomoo.tab")
    private var canvases: [UUID: NSView] = [:]
    private var presentedDesk: UUID?
    private var presentedTabs = Set<UUID>()
    private var unread = Set<UUID>()
    private var sidebar: NSScrollView { navigation.sidebar }
    private let tabBar = TabStrip()
    private let content = NSView()
    private lazy var codeHost = MonacoHost(container: content)
    private let root = WorkspaceContentView()
    var general = GeneralPreferences() {
        didSet {
            if oldValue.contentStyle != general.contentStyle {
                for case let files as FilesTabView in readers.values { files.controller.contentStyle = general.contentStyle }
                for case let reader as DocumentPane in readers.values { reader.contentStyle = general.contentStyle }
            }
            if oldValue.fontSize != general.fontSize { terminals.values.forEach(applyFont) }
            if !general.showHints { modifiersChanged([]) }
            if oldValue.titleMode != general.titleMode ||
                oldValue.inlineSingleVisibleTab != general.inlineSingleVisibleTab ||
                oldValue.autoCollapseSingleVisibleTab != general.autoCollapseSingleVisibleTab {
                updateNavigation(revealSelection: false)
            }
        }
    }

    private func applyFont(_ terminal: TerminalView) {
        terminal.action(general.fontSize > 0 ? "set_font_size:\(general.fontSize)" : "reset_font_size")
    }

    func resetFontSize() {
        if let activeTerminal { applyFont(activeTerminal) }
    }

    func displayTitle(_ tab: ContentTab) -> String { tabCaption(tab).title }

    // The marker is presentation only. Do not leak it into titles, CLI or persistence.
    func visibleCaption(_ tab: ContentTab) -> (title: String, original: String?) {
        let caption = tabCaption(tab)
        guard editedTabs.contains(tab.id) else { return caption }
        return ("• " + caption.title, (caption.original ?? caption.title) + " · " + localized("Edited"))
    }

    func tabCaption(_ tab: ContentTab) -> (title: String, original: String?) {
        guard tab.isTerminal, tab.title == nil, general.titleMode != .fixed else { return (tab.label, nil) }
        let terminal = terminals[tab.id]
        if general.titleMode == .automatic, let terminal, let title = terminal.compactProgramTitle {
            return (title, title == terminal.programTitle ? nil : terminal.programTitle)
        }
        if let folder = terminal?.folderTitle, !folder.isEmpty { return (folder, nil) }
        let folder = tab.directory.lastPathComponent
        return (folder.isEmpty ? tab.label : folder, nil)
    }

    private var launchDirectory: URL {
        general.inheritDirectory ? currentDirectory : workspaceRootOrHome(workspaceIndex)
    }
    private var titleRefreshPending = false
    private let closure = WorkspaceClosure()
    private var closed: Bool { closure.closed }
    var closingWindow: Bool { closure.closingWindow }
    var savingClosingOutput: Bool { closure.archivingWorkspace != nil || closure.closingWindow }
    var shutdownPending: Bool { closure.pending }

    // Archiving freezes layout mutations, but unrelated PTYs remain available.
    func blocksTerminalAccess(_ tab: UUID) -> Bool {
        guard let workspace = closure.archivingWorkspace else { return shutdownPending }
        guard let location = paneLocation(tab) else { return true }
        return state.workspaces[location.workspace].id == workspace
    }
    var terminalViews: [TerminalView] { Array(terminals.values) }

    func setClosingWindow(_ value: Bool) {
        guard !closed else { return }
        closure.setClosingWindow(value)
        window.ignoresMouseEvents = value
        if value { window.makeFirstResponder(nil) }
        else if !closed { window.makeFirstResponder((activeTerminal as NSView?) ?? readerResponder(focusedPaneID)) }
    }

    typealias CloseReview = WorkspaceClosure.Review

    func editorDocuments(_ ids: [UUID]? = nil) -> [DocumentPane] {
        if let ids { return ids.compactMap { readers[$0] as? DocumentPane } }
        return readers.values.compactMap { $0 as? DocumentPane }
    }

    func reviewDocuments(_ ids: [UUID]? = nil, interactive: Bool = true,
                         completion: @escaping (CloseReview?) -> Void) {
        guard !closed else { completion(nil); return }
        CloseReview.collect(readers, ids: ids, interactive: interactive, completion: completion)
    }

    func closeFilePanel(_ completion: @escaping (Bool) -> Void) {
        if let fileBrowser, fileBrowser.isOpen {
            fileBrowser.closeIfAllowed(completion: completion)
        } else {
            completion(allowClose?() != false)
        }
    }

    // Only UI actions can wait for a panel. A synchronous command must not
    // mutate the workspace later, after it has already reported failure.
    private func deferForFilePanel(_ perform: @escaping (WorkspaceWindow) -> Void) -> Bool {
        guard let fileBrowser, fileBrowser.isOpen else { return false }
        let source = state.selectedWorkspace
        fileBrowser.closeForNavigation { [weak self] allowed in
            guard let self, !shutdownPending else { return }
            guard allowed, state.selectedWorkspace == source else { updateNavigation(); return }
            perform(self)
        }
        return true
    }

    func accepts(_ review: CloseReview, ids: [UUID]? = nil, interactive: Bool = true) -> Bool {
        !closed && review.accepts(readers, ids: ids, alertWindow: interactive ? window : nil)
    }

    func stopForRemoval(_ ids: [UUID], interactive: Bool,
                        checkpoint: WorkspaceClosure.Checkpoint? = nil, beforeStop: @escaping () -> Bool = { true },
                        completion: @escaping (Bool) -> Void) {
        guard !layoutCommitInProgress() else { completion(false); return }
        closure.remove(ids, in: self, interactive: interactive, checkpoint: checkpoint, beforeStop: beforeStop) {
            completion($0 != nil)
        }
    }

    func commitClose(interactive: Bool, review: CloseReview,
                     validate: @escaping () -> Bool = { true }, completion: @escaping (Bool) -> Void) {
        guard let commitWindowClose else { completion(true); return }
        commitWindowClose(interactive, { [self] done in
            FileEditorInput.drain(editorDocuments()) { [self] ready in
                done(ready && closingWindow && accepts(review, interactive: interactive) && validate())
            }
        }, completion)
    }

    init(state: WindowState, engine: TerminalEngine, socketPath: String?, shellCommand: String? = nil,
         historyStore: WorkspaceStore? = nil) {
        self.historyStore = historyStore
        self.state = state
        self.engine = engine
        self.socketPath = socketPath
        self.shellCommand = shellCommand
        window = NavigationWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        (window as? NavigationWindow)?.modifiers = { [weak self] in self?.modifiersChanged($0) }
        (window as? NavigationWindow)?.shortcut = { [weak self] in self?.globalShortcut($0) ?? false }
        (window as? NavigationWindow)?.navigate = { [weak self] in self?.navigate($0) ?? false }
        (window as? NavigationWindow)?.toolClicked = { [weak self] view, event in
            guard let self, let id = presentedTabs.first(where: { self.readers[$0] === view }) else { return false }
            if focusedPaneID != id { _ = focusPane(id) }
            return (view as? ActivityView)?.handleEvent(event) == true
        }
        if let frame = state.windowFrame, frame.width >= 560, frame.height >= 360,
           let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) }) {
            window.setFrame(window.constrainFrameRect(frame, to: screen), display: false)
        } else if let front = NSApp.orderedWindows.first(where: {
            $0 is NavigationWindow && $0.isVisible && !$0.isMiniaturized && !$0.styleMask.contains(.fullScreen)
        }) {
            window.cascadeTopLeft(from: NSPoint(x: front.frame.minX + 22, y: front.frame.maxY - 22))
        } else {
            window.center()
        }
        collapsed = state.collapsedWorkspaces ?? []
        window.delegate = self
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 560, height: 360)
        configureViews()
        titles.onResolution = { [weak self] in
            guard let self, !self.closed else { return }
            self.titles.applyNames(to: &self.state.workspaces)
            self.renderNavigation(revealSelection: false)
            self.titleUpdated?()
        }
        updateNavigation()
    }

    func setBackgroundImage(_ image: CGImage?) {
        root.backdrop.wallpaper.layer?.contents = image
        root.backdrop.wallpaper.isHidden = image == nil
    }

    private var blurRadius: Int32 = 24
    private(set) var appliedWindowBlur: Int32?

    func previewGlass(opacity: Double, transparency: Double, windowBlur: Double, blur: Double, tint: NSColor = .clear) {
        window.appearance = WindowGlass.display.appearance
        root.backdrop.tint.layer?.backgroundColor = tint.cgColor
        root.backdrop.previewGlass(opacity: opacity, transparency: transparency, blur: blur)
        blurRadius = WindowGlass.display.radius(windowBlur)
        if window.isVisible && appliedWindowBlur != blurRadius { applyWindowBlur() }
    }

    private func applyWindowBlur() {
        let success = WindowBlur.apply(to: window, radius: blurRadius)
        appliedWindowBlur = success ? blurRadius : nil
        root.backdrop.fallbackBlur.isHidden = success || blurRadius == 0
    }

    private func configureViews() {
        window.appearance = WindowGlass.display.appearance
        root.wantsLayer = true
        root.layer?.cornerCurve = .continuous
        root.layer?.masksToBounds = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = root
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovable = false
        window.acceptsMouseMovedEvents = true
        root.buttons = Self.controls.map { _, title, symbol, action in
            let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
                ?? NSImage(systemSymbolName: "plus.square", accessibilityDescription: title)!
            let button = NSButton(image: icon, target: self, action: action)
            button.bezelStyle = .accessoryBarAction
            button.isBordered = false
            return button
        }
        NotificationCenter.default.addObserver(self, selector:#selector(shortcutsChanged),
                                               name:NomooShortcuts.changed, object:nil)
        window.titlebarSeparatorStyle = .none
        tabBar.setAccessibilityLabel(localized("Tabs"))
        root.preferredWidth = state.sidebarWidth
        root.widthChanged = { [weak self] width in
            self?.state.sidebarWidth = width
            self?.didChange?()
        }
        root.activity.target = self
        root.activity.action = #selector(openActivity)
        configureFooter()
        refreshButtonHints()
        root.install(sidebar: sidebar, tabs: tabBar, terminalArea: content)
        content.wantsLayer = true
    }

    private var workspaceIndex: Int {
        state.workspaces.firstIndex { $0.id == state.selectedWorkspace }!
    }
    private var deskIndex: Int {
        let workspace = state.workspaces[workspaceIndex]
        return workspace.desks.firstIndex { $0.id == workspace.selectedDesk }!
    }

    private var activeDesk: DeskState { state.workspaces[workspaceIndex].desks[deskIndex] }
    var focusedPaneID: UUID { activeDesk.focus }
    var focusedDocument: DocumentPane? { readers[focusedPaneID] as? DocumentPane }
    private var focusedFileTarget: (any FileCommandTarget)? {
        if let focusedDocument { return focusedDocument }
        return (readers[focusedPaneID] as? FilePreview)?.opener
    }
    private var focusedFileURL: URL? { activeDesk.layout.tab(focusedPaneID)?.file }
    var activeTerminal: TerminalView? { terminals[focusedPaneID] }
    var hasRunningSessions: Bool { terminals.values.contains { $0.hasLiveSession } }

    func hasRunningSessions(in workspace: WorkspaceState) -> Bool {
        workspace.desks.contains { desk in
            desk.layout.contents.contains { terminals[$0.id]?.hasLiveSession == true }
        }
    }
    var needsCloseConfirmation: Bool { terminals.values.contains(where: \.needsConfirmation) }

    func directory(for tab: ContentTab) -> URL {
        terminals[tab.id]?.workingDirectory ?? (readers[tab.id] as? FilesTabView)?.controller.directory ?? tab.directory
    }

    var currentDirectory: URL {
        activeDesk.layout.tab(focusedPaneID).map(directory(for:)) ?? state.workspaces[workspaceIndex].directory
    }

    func rootInputs(_ workspace: WorkspaceState) -> (terminals:[String], files:[String]) {
        var directories = Set<String>(), files = Set<String>()
        for desk in workspace.desks {
            for tab in desk.layout.contents {
                if let file = tab.file { files.insert(file.deletingLastPathComponent().path) }
                else if tab.isTerminal { directories.insert((terminals[tab.id]?.workingDirectory ?? tab.directory).path) }
            }
        }
        return (directories.sorted(),files.sorted())
    }

    private func explainRoot(_ id: UUID) {
        guard let workspace = state.workspaces.first(where: { $0.id == id }) else { return }
        let inputs = rootInputs(workspace), fixed = workspace.rootDirectory?.path
        Task { [weak self] in
            let result = await Task.detached {
                WorkspaceRootResolver.inspect(fixed:fixed, terminals:inputs.terminals, files:inputs.files)
            }.value
            guard let self, !closed, window.attachedSheet == nil,
                  state.workspaces.contains(where: { $0.id == id && $0.rootDirectory?.path == fixed }) else { return }
            let alert = NomooAlert()
            alert.messageText = localized(fixed == nil ? "Automatic Workspace Directory" : "Fixed Workspace Directory")
            var lines = [result.root ?? "—", localized("root." + result.reason)]
            if !result.directories.isEmpty {
                lines.append(localized("root." + result.source))
                lines += result.directories.prefix(6)
                if result.directories.count > 6 { lines.append("…") }
                lines += result.projects.prefix(6).map { $0 + "  " + (result.markers[$0] ?? "") }
            }
            alert.informativeText = lines.joined(separator:"\n")
            _ = await alert.beginSheetModal(for:window)
        }
    }

    private func workspaceRootOrHome(_ index:Int) -> URL {
        state.workspaces[index].availableRoot ?? FileManager.default.homeDirectoryForCurrentUser
    }

    var workspaceDirectory: URL { state.workspaces[workspaceIndex].availableRoot ?? currentDirectory }

    func show() {
        window.makeKeyAndOrderFront(nil)
        applyWindowBlur()
        showSelectedDesk()
    }

    @discardableResult
    func newWorkspace(directory: URL, name: String? = nil, background: Bool = false, root: URL? = nil) -> WorkspaceState? {
        guard root.map(WorkspaceState.usableDirectory) ?? true else { return nil }
        var workspace = WorkspaceState(directory: directory, name: name)
        workspace.rootDirectory = root
        guard background else { return openWorkspace(workspace) }
        guard !shutdownPending, !closed else { return nil }
        state.workspaces.append(workspace)
        guard buildCanvas(for: workspace.desks[0]) else {
            state.workspaces.removeLast()
            return nil
        }
        updateNavigation(revealSelection: false)
        didChange?()
        return workspace
    }

    @discardableResult
    func openWorkspace(_ workspace: WorkspaceState, background: Bool = false) -> WorkspaceState? {
        guard canOpenWorkspace(workspace.id, background: background) else { return nil }
        return applyWorkspace(archived[workspace.id] ?? workspace, background: background, committed: false)
    }

    private func canOpenWorkspace(_ id: UUID, background: Bool) -> Bool {
        !shutdownPending && (background || allowClose?() != false) && !shutdownPending &&
            !state.workspaces.contains(where: { $0.id == id })
    }

    func layoutForReopen(_ workspace: WorkspaceState, background: Bool) -> WindowState? {
        guard canOpenWorkspace(workspace.id, background: background) else { return nil }
        var next = snapshot()
        next.workspaces.append(snapshotWorkspace(workspace))
        if !background { next.selectedWorkspace = workspace.id }
        return next
    }

    func applyReopen(_ workspace: WorkspaceState, background: Bool) {
        _ = applyWorkspace(archived[workspace.id] ?? workspace, background: background, committed: true)
    }

    // Do not reveal tabs or start a shell until the active layout is durable.
    private func applyWorkspace(_ workspace: WorkspaceState, background: Bool, committed: Bool) -> WorkspaceState? {
        state.workspaces.append(workspace)
        if background {
            archived.removeValue(forKey:workspace.id)
            updateNavigation(revealSelection:false)
            didChange?()
            return workspace
        }
        let previous = state.selectedWorkspace
        state.selectedWorkspace = workspace.id
        if !showSelectedDesk() {
            // A committed restore stays reachable even if creating its first
            // surface fails. Keep the previous desk visible so it can be retried.
            if !committed { state.workspaces.removeLast() }
            state.selectedWorkspace = previous
            _ = showSelectedDesk()
            if !committed { return nil }
        }
        archived.removeValue(forKey: workspace.id)
        didChange?()
        return workspace
    }

    func stepWorkspace(by offset: Int) {
        let index = (workspaceIndex + offset + state.workspaces.count) % state.workspaces.count
        selectWorkspace(at: index)
    }

    private func selectWorkspace(at index: Int) {
        guard !closingWindow, !closed, state.workspaces.indices.contains(index), index != workspaceIndex else { return }
        let destination = state.workspaces[index].id
        if deferForFilePanel({ owner in
            if let index = owner.state.workspaces.firstIndex(where: { $0.id == destination }) {
                owner.selectWorkspace(at: index)
            }
        }) { return }
        // A file-panel confirmation can process background shell exits before returning.
        guard allowClose?() != false, !closed,
              state.workspaces.contains(where: { $0.id == destination }) else {
            if !closed { updateNavigation() }
            return
        }
        let previous = state.selectedWorkspace
        state.selectedWorkspace = destination
        guard showSelectedDesk(refreshTitles: false) else {
            state.selectedWorkspace = previous
            updateNavigation()
            return
        }
        didChange?()
    }

    // Prefer the adjacent pane with the greatest vertical overlap.
    private func filePane(from source: PaneState, in layout: SplitLayout, canvas: NSView) -> PaneState? {
        func frame(_ pane: PaneState) -> NSRect? {
            let view = (terminals[pane.selected] as NSView?) ?? readers[pane.selected]
            guard let target = view?.superview as? SplitTarget else { return nil }
            return target.convert(target.bounds, to: canvas)
        }
        canvas.layoutSubtreeIfNeeded()
        guard let origin = frame(source) else { return nil }
        var destination: PaneState?
        var nearestX = CGFloat.infinity
        var bestOverlap: CGFloat = 0
        var hasLeft = false
        for pane in layout.panes where pane.id != source.id {
            guard let rect = frame(pane) else { continue }
            let overlap = min(origin.maxY, rect.maxY) - max(origin.minY, rect.minY)
            guard overlap > 0 else { continue }
            if rect.maxX <= origin.minX { hasLeft = true }
            if rect.minX >= origin.maxX, rect.minX < nearestX || (rect.minX == nearestX && overlap > bestOverlap) {
                nearestX = rect.minX
                destination = pane
                bestOverlap = overlap
            }
        }
        // Opening another link from the rightmost pane should not split it again.
        return destination ?? (hasLeft ? source : nil)
    }

    // Resolve aliases once per open tab, not once per pair of paths. The
    // original URL remains the document's path for conflict and symlink checks.
    private func matchingFile(_ url: URL, in desk: DeskState, resolved: inout String?) -> ContentTab? {
        let files = desk.layout.contents
        if let exact = files.first(where: { $0.file == url || (readers[$0.id] as? DocumentPane)?.pendingCopyURL == url }) {
            return exact
        }
        guard files.contains(where: { $0.file != nil }) else { return nil }
        let target = resolved ?? url.resolvingSymlinksInPath().path
        resolved = target
        return files.first { tab in
            guard let file = tab.file else { return false }
            if let known = resolvedFiles[tab.id], known != target { return false }
            let path = file.resolvingSymlinksInPath().path
            resolvedFiles[tab.id] = path
            return path == target
        }
    }

    @discardableResult
    func newTab(file: URL? = nil, line: Int? = nil, backgroundSource: UUID? = nil) -> UUID? {
        insertTab(ContentTab(directory: file?.deletingLastPathComponent() ?? launchDirectory,
                             file: file, line: line), backgroundSource: backgroundSource)
    }

    func openTool(_ tool: ToolKind, directory: URL? = nil, picker: FileSearchModel? = nil,
                  reveal: URL? = nil, activity: ActivityView? = nil) -> Bool {
        guard !closed, window.attachedSheet == nil,
              let id = insertTab(ContentTab(directory: directory ?? currentDirectory, tool: tool),
                                 picker: picker, reveal: reveal) else { return false }
        if let activity { (readers[id] as? ActivityView)?.copyState(from: activity) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(readerResponder(id))
        return true
    }

    private func insertTab(_ pane: ContentTab, backgroundSource: UUID? = nil,
                           picker: FileSearchModel? = nil, reveal: URL? = nil) -> UUID? {
        let file = pane.file, line = pane.line
        let target = backgroundSource ?? focusedPaneID
        guard !shutdownPending, let location = paneLocation(target) else { return nil }
        let w = location.workspace, d = location.tab
        let current = state.workspaces[w].desks[d]
        let background = backgroundSource != nil
        // Rebuilding a visible split may steal keyboard focus. Reject before doing any work.
        guard !background || (file != nil && current.id != presentedDesk) else { return nil }
        var resolved: String?
        if let file {
            if var existing = matchingFile(file, in: current, resolved: &resolved) {
                if line != nil && existing.id == focusedPaneID { noteVisit(jump:true) }
                guard background || focusPane(existing.id) else { return nil }
                if let line {
                    if let reader = readers[existing.id] as? DocumentPane {
                        reader.showSource(line: line)
                    } else if let deferred = readers[existing.id] as? DeferredFile {
                        deferred.position = nil
                        deferred.jump = nil
                    }
                    existing.line = line
                    existing.position = nil
                    guard replaceContent(existing) else { return nil }
                    updateNavigation()
                    didChange?()
                }
                return existing.id
            }
        }
        guard let source = current.layout.containing(target), let canvas = canvases[current.id] else { return nil }
        let destination = file == nil ? source : filePane(from: source, in: current.layout, canvas: canvas)
        let replacement: SplitLayout
        if var group = destination {
            group.tabs.append(pane)
            group.selected = pane.id
            replacement = .terminal(group)
        } else {
            replacement = .pair(UUID(), .sideBySide, 0.5, .terminal(source), .terminal(PaneState(pane)))
        }
        guard let layout = current.layout.replacing(destination?.selected ?? target, with: replacement),
              createContent(pane, in: canvas, split: false, desk: current.id, layout: layout, picker: picker, reveal: reveal) else { return nil }
        if let resolved { resolvedFiles[pane.id] = resolved }
        state.workspaces[w].desks[d].layout = layout
        state.workspaces[w].desks[d].focus = pane.id
        WorkspaceLayout(owner: self).install(layout, in: canvas, deskID: current.id)
        if background { updateNavigation(revealSelection: false) }
        else { _ = showSelectedDesk() }
        didChange?()
        return pane.id
    }

    @discardableResult
    func newDesk(in workspaceID: UUID? = nil, directory: URL? = nil, fallback: URL? = nil, title: String? = nil,
                 background: Bool = false) -> UUID? {
        guard !shutdownPending, let workspace = state.workspaces.firstIndex(where: {
            $0.id == (workspaceID ?? state.selectedWorkspace)
        }), background || workspace == workspaceIndex else { return nil }
        let start = directory ?? state.workspaces[workspace].availableRoot ?? fallback ??
            (workspace == workspaceIndex ? launchDirectory : FileManager.default.homeDirectoryForCurrentUser)
        var entry = DeskState(pane: ContentTab(directory:start))
        entry.title = title
        let previous = state.workspaces[workspace].selectedDesk
        state.workspaces[workspace].desks.append(entry)
        if background {
            guard buildCanvas(for: entry) else {
                state.workspaces[workspace].desks.removeLast()
                return nil
            }
            updateNavigation(revealSelection: false)
            didChange?()
            return entry.focus
        }
        state.workspaces[workspace].selectedDesk = entry.id
        guard showSelectedDesk() else {
            state.workspaces[workspace].desks.removeLast()
            state.workspaces[workspace].selectedDesk = previous
            _ = showSelectedDesk()
            return nil
        }
        didChange?()
        return entry.focus
    }

    // Append without rebuilding the split hierarchy or detaching the current responder.
    func appendTerminal(beside target: UUID, directory: URL, title: String?, spawn: TerminalLaunch? = nil) -> UUID? {
        guard !shutdownPending, prepareTab(target), let pos = paneLocation(target) else { return nil }
        let desk = state.workspaces[pos.workspace].desks[pos.tab]
        guard var group = desk.layout.containing(target), let canvas = canvases[desk.id],
              let container = ((terminals[group.selected] as NSView?) ?? readers[group.selected])?.superview as? SplitTarget
        else { return nil }
        let tab = ContentTab(directory: directory, title: title)
        group.tabs.append(tab)
        guard let layout = desk.layout.replacing(target, with: .terminal(group)),
              let terminal = makeTerminal(tab, in: canvas, split: false, desk: desk.id, layout: layout, spawn: spawn)
        else { return nil }
        terminal.frame = container.bounds
        terminal.autoresizingMask = [.width, .height]
        container.addSubview(terminal)
        state.workspaces[pos.workspace].desks[pos.tab].layout = layout
        updateNavigation(revealSelection: false)
        didChange?()
        return tab.id
    }

    func restoreSidebarFocus() {
        if window.firstResponder === navigation.list {
            window.makeFirstResponder((activeTerminal as NSView?) ?? readerResponder(focusedPaneID))
        }
    }

    func renameTab(_ id: UUID) {
        guard window.attachedSheet == nil else { return }
        let manual: String?
        let current: String
        let alert = NomooAlert()
        if let workspace = state.workspaces.first(where: { $0.id == id }) {
            alert.messageText = localized("Rename Workspace")
            manual = workspace.manualTitle
            current = workspace.name
        } else if let desk = state.workspaces.lazy.flatMap(\.desks).first(where: { $0.id == id }) {
            alert.messageText = localized("Rename Desk")
            manual = desk.title
            current = titles.deskNames[id] ?? localized("Desk")
        } else if let tab = paneLocation(id)?.pane {
            alert.messageText = localized("Rename Tab")
            manual = tab.title
            current = displayTitle(tab)
        } else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = manual ?? ""
        field.placeholderString = manual == nil ? localized("Automatic") + " · " + current : localized("Automatic")
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: localized("Rename"))
        alert.addCancelButton("Cancel")
        let automatic = alert.addButton(withTitle: localized("Use Automatic Title"))
        automatic.isEnabled = manual != nil
        alert.beginSheetModal(for: window) { [weak self] response in
            let title: String
            switch response {
            case .alertFirstButtonReturn: title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            case .alertThirdButtonReturn: title = ""
            default: return
            }
            _ = self?.updateItem(id, title: title, status: nil)
        }
        field.selectText(nil)
    }

    private var hintModifiers: NSEvent.ModifierFlags = []

    func hint(for id: String?) -> String? {
        guard !hintModifiers.isEmpty, let id, let value = NomooShortcuts.current[id], !value.isEmpty,
              NomooShortcuts.equivalent(id).1 == hintModifiers else { return nil }
        return NomooShortcuts.display(value)
    }

    private func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        codeHost.modifierChanged(flags.contains(.command))
        let keys = general.showHints && acceptsWindowShortcut
            ? flags.intersection([.command, .shift, .option, .control]) : []
        guard hintModifiers != keys else { return }
        hintModifiers = keys
        updateFooterKeys()
        navigation.updateHints()
    }

    var openFileURLs: [URL] {
        [fileBrowser?.openDocumentURL].compactMap { $0 } + (state.workspaces + Array(archived.values)).flatMap { workspace in
            workspace.desks.flatMap { $0.layout.contents.compactMap(\.file) }
        }
    }

    func filesChanged(_ change: FileListChange, excluding source: FileToolsController) {
        trail.filesChanged(change)
        if fileBrowser !== source { fileBrowser?.filesChanged(change) }
        for case let files as FilesTabView in readers.values where files.controller !== source {
            files.controller.filesChanged(change)
        }
    }

    private var trail = NavigationTrail()

    private func point(_ id: UUID) -> NavigationPoint {
        let reader = readers[id] as? DocumentPane
        let deferred = readers[id] as? DeferredFile
        let position = reader?.readingPosition ?? deferred?.position
        return NavigationPoint(id: id, file: reader?.fileURL ?? deferred?.file ?? (readers[id] as? FilePreview)?.file,
                               offset: position?.source == true ? position?.offset : nil)
    }

    private func noteVisit(jump: Bool = false) {
        guard !closed, !closingWindow, !state.workspaces.isEmpty else { return }
        let id = focusedPaneID
        guard jump || trail.current?.id != id else { return }
        let leaving = trail.current.flatMap { point($0.id).offset }
        trail.visit(point(id), leaving:leaving, jump:jump)
    }

    private func openDestination(_ destination: NavigationPoint) -> Bool {
        var target = destination.id
        if paneLocation(target) == nil {
            guard let file = destination.file, let id = locateFile(file) else { return false }
            target = id
        } else if !prepareTab(target) || !focusPane(target) { return false }
        if let offset = destination.offset {
            (readers[target] as? DeferredFile)?.jump = (offset, destination.source)
            (readers[target] as? DocumentPane)?.jump(to: offset, source: destination.source)
        }
        return true
    }

    func goHistory(forward: Bool) {
        let origin = point(focusedPaneID)
        trail.restoring = true
        defer { trail.restoring = false }
        while let destination = trail.pop(forward:forward) {
            if openDestination(destination) {
                trail.push(origin, forward:forward)
                return
            }
        }
        NSSound.beep()
    }

    func lastEdit() {
        guard let edit = trail.lastEdit else { NSSound.beep(); return }
        if edit.id == focusedPaneID { noteVisit(jump:true) }
        if !openDestination(edit) { NSSound.beep() }
    }

    @discardableResult
    func locateFile(_ file: URL) -> UUID? {
        var resolved: String?
        let desks = [activeDesk] + state.workspaces[workspaceIndex].desks + state.workspaces.flatMap(\.desks)
        var visited = Set<UUID>()
        for desk in desks where visited.insert(desk.id).inserted {
            if let match = matchingFile(file, in: desk, resolved: &resolved) {
                return prepareTab(match.id) && focusPane(match.id) ? match.id : nil
            }
        }
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        return newTab(file:file)
    }

    func openLocalReference(_ url: URL, line: Int?) {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            showJump(recent: false, browsing: true, exactDirectory: url.standardizedFileURL)
        } else {
            _ = newTab(file: url, line: line)
        }
    }

    func showJump(recent: Bool, reference: String? = nil, externally: Bool = false, browsing: Bool = false,
                  exactDirectory: URL? = nil) {
        // A link in a Files preview can open another directory in the same panel.
        guard window.isKeyWindow || (exactDirectory != nil && fileBrowser?.isKeyPanel == true),
              window.attachedSheet == nil, !shutdownPending else { return }
        var files = trail.recent
        var seen = Set(files)
        for workspace in state.workspaces {
            for desk in workspace.desks {
                for tab in desk.layout.contents {
                    if let url = tab.file, seen.insert(url).inserted { files.append(url) }
                }
            }
        }
        if let active = focusedFileURL, files.first == active { files.append(files.removeFirst()) }
        let workspace = state.workspaces[workspaceIndex]
        let directory = exactDirectory ?? focusedFileURL?.deletingLastPathComponent() ?? currentDirectory
        let picker = FileSearchModel(recent: files, root: recent ? nil : directory,
                                     exactRoot: exactDirectory != nil, reference: reference)
        if !recent {
            let inputs = rootInputs(workspace)
            picker.configureScope(fixed:workspace.rootDirectory?.path, terminals:inputs.terminals, files:inputs.files)
        }
        fileBrowser?.showTree(root:directory,in:window,picker:picker,focusSearch:!browsing,
                              reveal:browsing && exactDirectory == nil ? focusedFileURL : nil) { [weak self] url,line,forceExternal in
            guard let self else { return }
            if forceExternal || reference != nil || line != nil || browsing {
                self.openReference?(url,line,self.window,forceExternal || (reference != nil && externally != self.general.useExternal))
            } else if self.locateFile(url) == nil { NSSound.beep() }
        }
    }

    private var acceptsWindowShortcut: Bool {
        window.isKeyWindow && !shutdownPending && window.attachedSheet == nil && NSApp.modalWindow == nil &&
            !(window.firstResponder is NSTextView) &&
            (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
    }

    private func globalShortcut(_ event: NSEvent) -> Bool {
        if event.type == .flagsChanged {
            return acceptsWindowShortcut && NomooShortcuts.current["quickFile"] == "double-shift" && performCommand("quickFile")
        }
        if let activity = readers[focusedPaneID] as? ActivityView, activity.handleShortcut(event) { return true }
        let action = NomooShortcuts.action(event)
        if let files = readers[focusedPaneID] as? FilesTabView, let action,
           window.attachedSheet == nil, NSApp.modalWindow == nil,
           (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
           NomooShortcuts.filePanelIDs.contains(action) || NomooShortcuts.documentIDs.contains(action) || action == "quickFileKey",
           event.isARepeat || files.controller.handleShortcut(action) { return true }
        if handleTerminalFind(event, action: action) { return true }
        guard acceptsWindowShortcut, let id = action else { return false }
        if NomooShortcuts.numberedIDs.contains(id) { return navigateByNumber(id, event: event) }
        if NomooShortcuts.documentIDs.contains(id) {
            guard focusedFileTarget != nil else { return false }
            return event.isARepeat || performCommand(id)
        }
        guard Self.windowCommands.contains(id) else { return false }
        if let terminal = window.firstResponder as? TerminalView, terminal.hasBinding(event) {
            terminal.keyDown(with: event)
            return true
        }
        return event.isARepeat || performCommand(id)
    }

    private func navigate(_ event: NSEvent) -> Bool {
        if let activity = readers[focusedPaneID] as? ActivityView, activity.handleEvent(event) { return true }
        let action = NomooShortcuts.action(event)
        if handleTerminalFind(event, action: action) { return true }
        guard acceptsWindowShortcut, let id = action else { return false }
        switch id {
        case "previousTab", "previousTabAlt", "nextTab", "nextTabAlt", "previousDesk", "nextDesk":
            return performCommand(id)
        case let key where NomooShortcuts.documentIDs.contains(key):
            guard focusedFileTarget != nil else { return false }
            return event.isARepeat || performCommand(key)
        default:
            return NomooShortcuts.numberedIDs.contains(id) && navigateByNumber(id, event: event)
        }
    }

    private func navigateByNumber(_ key: String, event: NSEvent) -> Bool {
        // Consume unused slots as well, so a number never leaks into the terminal.
        guard !event.isARepeat, let row = navigation.rows.first(where: { $0.switchKey == key }) else { return true }
        selectSidebarRow(row, selectingBranch: false)
        return true
    }

    func stepTab(by offset: Int) {
        let desk = activeDesk
        let tabs = desk.layout.contents
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == desk.focus }) else { return }
        _ = focusPane(tabs[(index + offset + tabs.count) % tabs.count].id)
    }

    func focusDesk(_ id: UUID) -> Bool {
        guard let group = state.workspaces.lazy.flatMap(\.desks).first(where: { $0.id == id }),
              prepareTab(group.focus) else { return false }
        return focusPane(group.focus)
    }

    func stepDesk(by offset: Int) {
        let count = state.workspaces[workspaceIndex].desks.count
        selectDesk(at: (deskIndex + offset + count) % count)
    }

    private func selectDesk(at index: Int) {
        let workspace = workspaceIndex
        guard state.workspaces[workspace].desks.indices.contains(index), index != deskIndex else { return }
        let previous = state.workspaces[workspace].selectedDesk
        state.workspaces[workspace].selectedDesk = state.workspaces[workspace].desks[index].id
        guard showSelectedDesk(refreshTitles: false) else {
            state.workspaces[workspace].selectedDesk = previous
            updateNavigation()
            return
        }
        didChange?()
    }

    static let windowCommands: Set<String> = [
        "quickFile","recentFiles","lastLocation","goBack","goForward",
        "commands","shortcutSettings","quickFileKey","newWorkspaceFromFolder","setRoot","revealFile",
        "toggleWorkspace","toggleDeskDisclosure","toggleDesk","renameDesk","deleteDesk","renameTab","tabStatus","sendNotice",
        "previousPane","paneLeft","paneRight","paneUp","paneDown","toggleFullScreen"
    ]

    func canPerformCommand(_ id: String) -> Bool {
        guard !shutdownPending, window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        if NomooShortcuts.documentIDs.contains(id) {
            return focusedFileTarget?.canHandleShortcut(id) == true
        }
        switch id {
        case "previousPane","nextPane","paneLeft","paneRight","paneUp","paneDown": return activeDesk.layout.panes.count > 1
        case "toggleWorkspace": return state.sidebarVisible
        case "toggleDeskDisclosure": return state.sidebarVisible
        case "toggleDesk":
            guard state.sidebarVisible else { return false }
            if let index = navigation.list.deskRows?.lowerBound, navigation.rows.indices.contains(index) {
                return navigation.rows[index].regularTabCount > 0
            }
            return sidebarForDesk(activeDesk).regularCount > 0
        case "zoomIn","zoomOut","zoomReset": return activeTerminal != nil
        default: return true
        }
    }

    @discardableResult
    func performCommand(_ id: String) -> Bool {
        guard canPerformCommand(id) else { return false }
        switch id {
        case "chooseWorkspace":
            if deferForFilePanel({ $0.addWorkspace() }) { return true }
            return newWorkspace(directory: currentDirectory) != nil
        case "renameWorkspace": renameTab(state.selectedWorkspace)
        case "closeWorkspace": closeWorkspace()
        case "previousWorkspace": stepWorkspace(by: -1)
        case "nextWorkspace": stepWorkspace(by: 1)
        case "toggleSidebar": toggleSidebar()
        case "newDesk": return newDesk() != nil
        case "newTab": return newTab() != nil
        case "splitRight": return split(.sideBySide) != nil
        case "splitDown": return split(.stacked) != nil
        case "nextPane": stepPane()
        case "previousDesk": stepDesk(by: -1)
        case "nextDesk": stepDesk(by: 1)
        case "previousTab", "previousTabAlt": stepTab(by: -1)
        case "nextTab", "nextTabAlt": stepTab(by: 1)
        case "zoomIn": activeTerminal?.action("increase_font_size:1")
        case "zoomOut": activeTerminal?.action("decrease_font_size:1")
        case "zoomReset": resetFontSize()
        case "recentFiles": showJump(recent: true)
        case "lastLocation": lastEdit()
        case "goBack": goHistory(forward: false)
        case "goForward": goHistory(forward: true)
        case "commands": showCommands?()
        case "shortcutSettings": showShortcutSettings?()
        case "quickFile", "quickFileKey":
            let selected = activeTerminal?.selectionText().flatMap(FileReference.selectedReference)
            showJump(recent:false, reference:selected.flatMap { FileReference.searchSeed($0) == nil ? nil : $0 })
        case "newWorkspaceFromFolder": chooseRoot()
        case "setRoot": chooseRoot(for:state.selectedWorkspace)
        case "revealFile":
            let url = focusedFileURL ?? currentDirectory
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case "toggleWorkspace": toggleBranch(state.selectedWorkspace)
        case "toggleDeskDisclosure", "toggleDesk":
            collapsed.remove(state.selectedWorkspace)
            toggleDesk(activeDesk.id, id == "toggleDesk" ? .regularTabs : .disclosure)
        case "renameDesk": renameTab(activeDesk.id)
        case "renameTab": renameTab(focusedPaneID)
        case "deleteDesk": closeItem(activeDesk.id)
        case "tabStatus":
            let anchor = (activeTerminal as NSView?) ?? readers[focusedPaneID] ?? content
            itemMenu(focusedPaneID, quick:true)?.popUp(positioning:nil, at:NSPoint(x:12,y:anchor.isFlipped ? 8 : anchor.bounds.maxY-8), in:anchor)
        case "sendNotice": sendNotice?(focusedPaneID)
        case "previousPane": stepPane(by:-1)
        case "paneLeft","paneRight","paneUp","paneDown": focusAdjacentPane(id)
        case "toggleFullScreen": window.toggleFullScreen(nil)
        default: return focusedFileTarget?.handleShortcut(id) == true
        }
        return true
    }

    // Use rendered edges, including unequal nested splits. Never jump diagonally or wrap at an edge.
    private func focusAdjacentPane(_ direction:String) {
        window.layoutIfNeeded()
        func rect(_ id:UUID) -> NSRect? {
            guard let pane = ((terminals[id] as NSView?) ?? readers[id])?.superview as? SplitTarget else { return nil }
            return pane.convert(pane.bounds, to:nil)
        }
        guard let origin = rect(focusedPaneID) else { return }
        let horizontal = direction == "paneLeft" || direction == "paneRight"
        var nearest: (id:UUID, distance:CGFloat, offset:CGFloat)?
        for pane in activeDesk.layout.panes where pane.selected != focusedPaneID {
            guard let other = rect(pane.selected) else { continue }
            let distance: CGFloat
            switch direction {
            case "paneLeft": distance = origin.minX - other.maxX
            case "paneRight": distance = other.minX - origin.maxX
            case "paneUp": distance = other.minY - origin.maxY
            default: distance = origin.minY - other.maxY
            }
            let overlap = horizontal ? min(origin.maxY,other.maxY) - max(origin.minY,other.minY)
                                     : min(origin.maxX,other.maxX) - max(origin.minX,other.minX)
            guard distance >= -0.5, overlap > 0 else { continue }
            let offset = horizontal ? abs(origin.midY-other.midY) : abs(origin.midX-other.midX)
            if let nearest, (nearest.distance,nearest.offset) <= (distance,offset) { continue }
            nearest = (pane.selected,distance,offset)
        }
        if let nearest { _ = focusPane(nearest.id) }
    }

    func stepPane(by offset: Int = 1) {
        let panes = activeDesk.layout.panes
        guard let index = panes.firstIndex(where: { $0.selected == focusedPaneID }) else { return }
        _ = focusPane(panes[(index + offset + panes.count) % panes.count].selected)
    }

    private func paneLocation(_ id: UUID) -> (workspace: Int, tab: Int, pane: ContentTab)? {
        guard let w = state.workspaces.firstIndex(where: { $0.id == state.selectedWorkspace }) else { return nil }
        let selected = state.workspaces[w]
        guard let d = selected.desks.firstIndex(where: { $0.id == selected.selectedDesk }) else { return nil }
        if let pane = selected.desks[d].layout.tab(id) { return (w, d, pane) }
        for (workspaceIndex, workspace) in state.workspaces.enumerated() {
            for (deskIndex, entry) in workspace.desks.enumerated() where workspaceIndex != w || deskIndex != d {
                if let pane = entry.layout.tab(id) {
                    return (workspaceIndex, deskIndex, pane)
                }
            }
        }
        return nil
    }

    func prepareTab(_ id: UUID) -> Bool {
        guard !closed, let position = paneLocation(id) else { return false }
        let group = state.workspaces[position.workspace].desks[position.tab]
        return isLoaded(id) || (canvases[group.id] == nil && buildCanvas(for: group))
    }

    func hasTab(_ id: UUID) -> Bool { paneLocation(id) != nil }
    func containsPane(_ id: UUID) -> Bool { isLoaded(id) && hasTab(id) }

    @discardableResult
    func focusPane(_ id: UUID) -> Bool {
        guard !closingWindow, !closed, isLoaded(id), var position = paneLocation(id) else { return false }
        if state.workspaces[position.workspace].id != state.selectedWorkspace {
            // The save prompt may process another close while its event loop is running.
            guard allowClose?() != false, !closingWindow, !closed, isLoaded(id),
                  let current = paneLocation(id) else { return false }
            position = current
        }
        let workspace = state.workspaces[position.workspace]
        state.selectedWorkspace = workspace.id
        state.workspaces[position.workspace].selectedDesk = workspace.desks[position.tab].id
        let entry = workspace.desks[position.tab]
        if var group = entry.layout.containing(id), group.selected != id, let canvas = canvases[entry.id] {
            group.selected = id
            guard let layout = entry.layout.replacing(id, with: .terminal(group)) else { return false }
            state.workspaces[position.workspace].desks[position.tab].layout = layout
            let selected = (terminals[id] as NSView?) ?? readers[id]
            if let container = selected?.superview as? SplitTarget {
                container.target = id
                for content in group.tabs {
                    readers[content.id]?.isHidden = content.id != id
                }
            } else {
                WorkspaceLayout(owner: self).install(layout, in: canvas, deskID: entry.id)
            }
        }
        state.workspaces[position.workspace].desks[position.tab].focus = id
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        let shown = showSelectedDesk(refreshTitles: false)
        if shown {
            let view = (terminals[id] as NSView?) ?? readers[id]
            let strip = tabBar.isHidden ? (view?.superview as? SplitTarget)?.strip : tabBar
            strip?.revealSelection()
        }
        didChange?()
        return shown
    }

    enum SplitFailure: String, Error {
        case unavailable = "The window is closing or busy."
        case missingTarget = "The target tab is no longer in the layout."
        case dialog = "Dismiss the open dialog before splitting this pane."
        case composition = "Finish text composition before splitting this pane."
        case insufficientSpace = "Not enough space to split this pane. Enlarge the window or adjust the split ratio."
        case loadDesk = "Could not load the target desk."
        case createTerminal = "Ghostty could not create the new terminal surface."
    }

    // Only a user-initiated split should open an alert. Automation receives the
    // same failure directly, without leaving a sheet that blocks the next call.
    @discardableResult
    func split(_ axis: SplitAxis, target id: UUID? = nil) -> UUID? {
        switch splitTerminal(axis, target: id ?? focusedPaneID) {
        case .success(let created): return created
        case .failure(let reason):
            if reason == .createTerminal { showTerminalError() }
            return nil
        }
    }

    func splitTerminal(_ axis: SplitAxis, target id: UUID, before: Bool = false, ratio: Double = 0.5,
                       directory: URL? = nil, title: String? = nil, background: Bool = false) -> Result<UUID, SplitFailure> {
        guard !closed, !shutdownPending else { return .failure(.unavailable) }
        guard let location = paneLocation(id) else { return .failure(.missingTarget) }
        let entry = state.workspaces[location.workspace].desks[location.tab]
        let inherited = general.inheritDirectory ? self.directory(for: location.pane)
            : workspaceRootOrHome(location.workspace)
        let pane = ContentTab(directory:directory ?? inherited,title:title)
        guard let group = entry.layout.containing(id) else { return .failure(.missingTarget) }
        let pair = SplitLayout.splitting(group, adding: pane, axis: axis, before: before, share: ratio)
        guard let layout = entry.layout.replacing(id, with: pair) else { return .failure(.missingTarget) }
        if let problem = layoutBlocker(entry.id, layout: layout) { return .failure(problem) }
        guard prepareTab(id), let canvas = canvases[entry.id] else { return .failure(.loadDesk) }
        guard makeTerminal(pane, in: canvas, split: true, desk: entry.id, layout: layout) != nil else {
            return .failure(.createTerminal)
        }
        state.workspaces[location.workspace].desks[location.tab].layout = layout
        if !background && entry.id == activeDesk.id {
            state.workspaces[location.workspace].desks[location.tab].focus = pane.id
        }
        refreshLayouts([entry.id], background:background)
        return .success(pane.id)
    }

    /// Template import is lazy, just like restored desks. No shell starts until the desk is used.
    func appendLayout(_ desk:DeskState, to workspaceID:UUID) -> Bool {
        guard !closed, !shutdownPending, let w = state.workspaces.firstIndex(where:{ $0.id == workspaceID }) else { return false }
        state.workspaces[w].desks.append(desk)
        updateNavigation(revealSelection:false)
        didChange?()
        return true
    }

    func changeLayout(_ layout:SplitLayout, desk:UUID, workspace:UUID) -> Bool {
        guard let w = state.workspaces.firstIndex(where:{ $0.id == workspace }),
              let d = state.workspaces[w].desks.firstIndex(where:{ $0.id == desk }),
              canUpdateLayout(desk, layout:layout) else { return false }
        state.workspaces[w].desks[d].layout = layout
        refreshLayouts([desk],background:true)
        return true
    }

    private func canUpdateLayout(_ desk: UUID, layout: SplitLayout) -> Bool {
        layoutBlocker(desk, layout: layout) == nil
    }

    private func layoutBlocker(_ desk: UUID, layout: SplitLayout) -> SplitFailure? {
        guard !closed, !shutdownPending else { return .unavailable }
        if desk == presentedDesk {
            guard window.attachedSheet == nil, NSApp.modalWindow == nil else { return .dialog }
            if (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return .composition }
        }
        return layout.fits(in: content.bounds.size) ? nil : .insufficientSpace
    }

    private var maintainingFocus = false
    private func refreshLayouts(_ ids:Set<UUID>, background:Bool) {
        // Reparent existing views without activating any other window or desk.
        let preserve = background && presentedDesk.map(ids.contains) == true
        let responder = preserve ? window.firstResponder as? NSView : nil
        maintainingFocus = preserve
        defer { maintainingFocus = false }
        for id in ids {
            guard let canvas = canvases[id] else { continue }
            if let desk = state.workspaces.lazy.flatMap(\.desks).first(where:{ $0.id == id }) {
                WorkspaceLayout(owner: self).install(desk.layout, in: canvas, deskID: id)
            } else {
                canvases.removeValue(forKey:id)?.removeFromSuperview()
            }
        }
        if !background && ids.contains(activeDesk.id) {
            _ = showSelectedDesk()
        } else {
            if let responder, responder.window === window, !responder.isHiddenOrHasHiddenAncestor,
               window.firstResponder !== responder { window.makeFirstResponder(responder) }
            if preserve { updateVisibility() }
            updateNavigation(revealSelection:false)
        }
        didChange?()
    }

    func closePane() {
        closePane(focusedPaneID, confirm: true)
    }

    func closePane(_ id: UUID, confirm: Bool) {
        guard !shutdownPending, let initial = paneLocation(id) else { return }
        let target = initial.pane
        let parent = state.workspaces[initial.workspace]
        let last = parent.desks.count == 1 && parent.desks[0].layout.contents.count == 1
        let consequence = last ? localized(" This also removes the empty desk and workspace without archiving them.") : ""
        if confirm, general.confirmTerminal, target.isTerminal,
           !closure.confirmRemoval(localized("Close"), name: target.label, detail: localized("The terminal session and its running tasks will end.") + consequence,
                           commandW: true) { return }
        guard !shutdownPending, let current = paneLocation(id) else { return }
        let desk = state.workspaces[current.workspace].desks[current.tab]
        requestRemoval([id], desk: desk, workspace: state.workspaces[current.workspace])
    }

    func closeWorkspace() { closeWorkspace(state.selectedWorkspace) }

    private func commitArchive(_ id: UUID, expected: WorkspaceState,
                               completion: @escaping WorkspaceClosure.ArchiveCompletion) throws {
        guard closure.archivingWorkspace == id, id != state.selectedWorkspace || allowClose?() != false,
              closure.archivingWorkspace == id,
              let index = state.workspaces.firstIndex(where: { $0.id == id }) else { throw CocoaError(.userCancelled) }
        let before = snapshot()
        var next = before
        let workspace = next.removeWorkspace(at: index)
        guard workspace.terminalHistoryIDs == expected.terminalHistoryIDs else { throw CocoaError(.fileWriteUnknown) }
        guard let persistArchive else { completion(.success(next)); return }
        persistArchive(before, next, workspace) { result in completion(result.map { next }) }
    }

    // Apply membership only. Focus, geometry and unrelated edits can change
    // during the write. The last workspace needs the exact successor saved on disk.
    private func applyArchive(_ id: UUID, next: WindowState) {
        let selected = state.selectedWorkspace == id
        if let index = state.workspaces.firstIndex(where: { $0.id == id }) {
            let removed = state.workspaces.remove(at: index)
            archived[id] = snapshotWorkspace(removed)
        }
        if state.workspaces.isEmpty { state.workspaces = next.workspaces }
        if selected { state.selectedWorkspace = next.selectedWorkspace }
        collapsed.remove(id)
        if selected { _ = showSelectedDesk() } else { updateNavigation() }
        if persistArchive != nil { didCommitLayout?() } else { didChange?() }
    }

    func hasUnsavedChanges(_ id: UUID) -> Bool {
        guard let document = readers[id] as? DocumentPane else { return false }
        return document.dirty || document.isSaving
    }

    private func closeWorkspace(_ id: UUID) {
        guard !shutdownPending, let workspace = state.workspaces.first(where: { $0.id == id }),
              closure.confirmRemoval(localized("Close"), name: workspace.name,
                detail: localized("Sessions keep running in this window until it closes or Nomoo quits. Use Workspace History to return.")) else { return }
        if id == state.selectedWorkspace, deferForFilePanel({ $0.archiveAfterConfirmation(id) }) { return }
        archiveAfterConfirmation(id)
    }

    private func archiveAfterConfirmation(_ id: UUID) {
        archiveWorkspace(id) { [weak self] result in
            guard let self, !closed, case .failure(let error) = result else { return }
            let alert = NomooAlert()
            alert.messageText = localized("Could not save workspace")
            alert.informativeText = error.localizedDescription
            alert.addCancelButton("Keep Open")
            alert.beginSheetModal(for: window)
        }
    }

    func archiveWorkspace(_ id: UUID, validate: @escaping () throws -> Void = {},
                          completion: @escaping WorkspaceCheckpoints.WriteCompletion) {
        guard !layoutCommitInProgress(), !shutdownPending, let workspace = state.workspaces.first(where: { $0.id == id }) else {
            completion(.failure(CocoaError(.userCancelled)))
            return
        }
        closure.archive(workspace: id, operation: { [self] done in
            let prepared: WorkspaceCheckpoints.WriteCompletion = { [self] result in
                do {
                    try result.get()
                    try validate()
                    try commitArchive(id, expected: workspace, completion: done)
                } catch { done(.failure(error)) }
            }
            if let checkpointArchive { checkpointArchive(workspace, prepared) }
            else { prepared(.success(())) }
        }) { [self] result in
            completion(result.map { applyArchive(id, next: $0) })
        }
    }

    private func deleteDesk(_ id: UUID) {
        guard let parent = state.workspaces.first(where: { $0.desks.contains { $0.id == id } }),
              let desk = parent.desks.first(where: { $0.id == id }) else { return }
        requestRemoval(desk.layout.contents.map(\.id), desk: desk, workspace: parent)
    }

    private func requestRemoval(_ ids: [UUID], desk: DeskState, workspace: WorkspaceState) {
        let closesWorkspace = workspace.desks.count == 1 && desk.layout.contents.count == ids.count
        let workspaceID = workspace.id, deskID = desk.id
        if closesWorkspace && workspaceID == state.selectedWorkspace {
            if deferForFilePanel({ $0.requestRemoval(ids, desk: desk, workspace: workspace) }) { return }
            guard allowClose?() != false, !shutdownPending,
                  let current = state.workspaces.first(where: { $0.id == workspaceID }),
                  current.desks.count == 1, current.desks[0].id == deskID,
                  current.desks[0].layout.contents.map(\.id) == ids else { return }
        }
        guard !layoutCommitInProgress() else { return }
        closure.remove(ids, in: self, interactive: true, checkpoint: nil, beforeStop: { true }) { [weak self] review in
            guard let review, let self else { return }
            finishRemoval(ids, desk: deskID, workspace: workspaceID, review: review) { _ in }
        }
    }

    func commitRemoval(_ scope: RemovalScope, checkpoints: WorkspaceCheckpoints,
                       validate: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        guard scope.owner == state.id, scope.desks.count == 1, let desk = scope.desks.first else {
            completion(false)
            return
        }
        finishRemoval(scope.tabs, desk: desk, workspace: scope.workspace, review: CloseReview(),
                      checkpoints: checkpoints, validate: validate, completion: completion)
    }

    private func finishRemoval(_ ids: [UUID], desk: UUID, workspace: UUID, review: CloseReview,
                               checkpoints: WorkspaceCheckpoints? = nil, validate: @escaping () -> Bool = { true },
                               completion: @escaping (Bool) -> Void) {
        guard !shutdownPending, !ids.isEmpty,
              let w = state.workspaces.firstIndex(where: { $0.id == workspace }),
              let d = state.workspaces[w].desks.firstIndex(where: { $0.id == desk }) else { completion(false); return }
        let entry = state.workspaces[w].desks[d]
        let members = Set(ids)
        let removed = entry.layout.contents.filter { members.contains($0.id) }
        guard removed.count == ids.count else { completion(false); return }
        let interactive = checkpoints == nil
        if removed.count == entry.layout.contents.count, state.workspaces[w].desks.count == 1,
           state.workspaces.count == 1, archived.isEmpty {
            setClosingWindow(true)
            commitClose(interactive: interactive, review: review, validate: validate) { [self] saved in
                guard saved else { setClosingWindow(false); completion(false); return }
                removeDesk(entry, retireHistory: false)
                window.close()
                completion(true)
            }
            return
        }

        let histories = Set(removed.compactMap { $0.isTerminal ? ($0.historyID ?? $0.id) : nil })
        // Reserve the same successor for both the disk snapshot and live layout.
        let replacement = state.workspaces.count == 1 && state.workspaces[w].desks.count == 1 &&
            removed.count == entry.layout.contents.count
            ? WorkspaceState(directory: FileManager.default.homeDirectoryForCurrentUser) : nil
        func removing(from source: WindowState) -> WindowState {
            var next = source
            let current = source.workspaces[w].desks[d]
            if let remaining = current.layout.removingTabs(members) {
                next.workspaces[w].desks[d].layout = remaining
                if members.contains(current.focus) {
                    let previous = current.layout.containing(current.focus)?.id
                    let panes = remaining.panes
                    next.workspaces[w].desks[d].focus = (panes.first { $0.id == previous } ?? panes[0]).selected
                }
            } else if next.workspaces[w].desks.count > 1 {
                next.workspaces[w].desks.remove(at: d)
                if next.workspaces[w].selectedDesk == desk {
                    let desks = next.workspaces[w].desks
                    next.workspaces[w].selectedDesk = desks[min(d, desks.count - 1)].id
                }
            } else {
                if let replacement { next.workspaces.append(replacement) }
                _ = next.removeWorkspace(at: w)
            }
            return next
        }
        func apply() {
            let selected = activeDesk.id == desk
            state = removing(from: state)
            if let remaining = state.workspaces.first(where: { $0.id == workspace })?.desks.first(where: { $0.id == desk }) {
                for id in ids { removeTerminal(id) }
                if let canvas = canvases[desk] { WorkspaceLayout(owner: self).install(remaining.layout, in: canvas, deskID: desk) }
            } else {
                if !state.workspaces.contains(where: { $0.id == workspace }) { collapsed.remove(workspace) }
                removeDesk(entry, retireHistory: false)
            }
            if selected { _ = showSelectedDesk() } else { updateNavigation() }
            if interactive { didChange?() } else { didCommitLayout?() }
            completion(true)
        }
        guard let checkpoints else {
            for id in histories { discardHistory?(id) }
            apply()
            return
        }
        setClosingWindow(true)
        checkpoints.saveRemoval(removing(from: snapshot()), retiring: histories, review: { [self] done in
            FileEditorInput.drain(editorDocuments(ids)) { [self] ready in
                done(ready && closingWindow && state.workspaces.indices.contains(w) &&
                    state.workspaces[w].id == workspace && state.workspaces[w].desks.indices.contains(d) &&
                    state.workspaces[w].desks[d].id == desk && validate())
            }
        }) { [self] result in
            setClosingWindow(false)
            guard case .success = result else { completion(false); return }
            apply()
        }
    }

    func destroyArchive(_ id: UUID) {
        guard let workspace = archived.removeValue(forKey: id) else { return }
        for desk in workspace.desks { removeDesk(desk) }
    }

    private func removeDesk(_ entry: DeskState, retireHistory: Bool = true) {
        for pane in entry.layout.contents {
            if retireHistory && pane.isTerminal { discardHistory?(pane.historyID ?? pane.id) }
            removeTerminal(pane.id)
        }
        canvases.removeValue(forKey: entry.id)?.removeFromSuperview()
    }

    private func removeTerminal(_ id: UUID) {
        resolvedFiles[id] = nil
        if editedTabs.remove(id) != nil { window.isDocumentEdited = !editedTabs.isEmpty }
        (readers[id] as? ActivityView)?.setPresented(false)
        (readers[id] as? FilesTabView)?.controller.disposeTab()
        (readers[id] as? DeferredFile)?.cancel()
        (readers[id] as? SystemFilePreview)?.setPresented(false)
        (readers[id] as? DocumentPane)?.closeDocument()
        readers.removeValue(forKey: id)?.removeFromSuperview()
        unread.remove(id)
        guard let terminal = terminals.removeValue(forKey: id) else { return }
        if window.firstResponder === terminal { window.makeFirstResponder(nil) }
        terminal.close()
        terminal.removeFromSuperview()
        unread.remove(id)
    }

    func toggleSidebar() {
        state.sidebarVisible.toggle()
        renderNavigation()
        didChange?()
    }

    func markUnread(_ id: UUID) {
        guard containsPane(id) else { return }
        // Successful background delivery must leave the foreground responder alone.
        unread.insert(id)
        renderNavigation(revealSelection: false)
    }

    var unreadPane: UUID? {
        state.workspaces.lazy.flatMap(\.desks).lazy.flatMap { $0.layout.contents }
            .first(where: { unread.contains($0.id) })?.id
    }

    func snapshot() -> WindowState {
        var result = state
        result.workspaces = state.workspaces.map(snapshotWorkspace)
        result.windowFrame = window.frame
        result.collapsedWorkspaces = collapsed
        return result
    }

    func snapshotWorkspace(_ workspace: WorkspaceState) -> WorkspaceState {
        var result = workspace
        for index in workspace.desks.indices {
            result.desks[index].layout = workspace.desks[index].layout.mappingTabs { tab in
                var updated = tab
                updated.directory = directory(for: tab)
                if let reader = readers[tab.id] as? DocumentPane { updated.position = reader.readingPosition }
                if let file = readers[tab.id] as? DeferredFile { updated.position = file.position }
                return updated
            }
        }
        return result
    }

    @discardableResult
    private func showSelectedDesk(refreshTitles: Bool = true) -> Bool {
        let entry = activeDesk
        if canvases[entry.id] == nil, !buildCanvas(for: entry) {
            showTerminalError()
            return false
        }
        selectedBranch = nil
        if presentedDesk != entry.id {
            if let previous = presentedDesk { canvases[previous]?.isHidden = true }
            presentedDesk = entry.id
            canvases[entry.id]?.isHidden = false
        }
        content.layoutSubtreeIfNeeded()
        updateVisibility()
        // AppKit can synchronously notify us of this same focus change. Apply
        // the unread update before refreshing the sidebar once for both.
        let previous = maintainingFocus
        maintainingFocus = true
        window.makeFirstResponder((terminals[entry.focus] as NSView?) ?? readerResponder(entry.focus))
        consumeUnread(entry.focus)
        maintainingFocus = previous
        if refreshTitles { updateNavigation() }
        else { renderNavigation() }
        return true
    }

    private func makeCanvas() -> NSView {
        let canvas = NSView(frame: content.bounds)
        canvas.autoresizingMask = [.width, .height]
        canvas.isHidden = true
        content.addSubview(canvas, positioned: .below, relativeTo: nil)
        return canvas
    }

    private func buildCanvas(for entry: DeskState) -> Bool {
        guard !shutdownPending else { return false }
        let canvas = makeCanvas()
        var created: [UUID] = []
        for pane in entry.layout.contents {
            guard createContent(pane, in: canvas, split: !created.isEmpty, desk: entry.id, layout: entry.layout) else {
                created.forEach(removeTerminal)
                canvas.removeFromSuperview()
                return false
            }
            created.append(pane.id)
        }
        canvases[entry.id] = canvas
        WorkspaceLayout(owner: self).install(entry.layout, in: canvas, deskID: entry.id)
        return true
    }

    private func createContent(_ pane: ContentTab, in canvas: NSView, split: Bool, desk: UUID, layout: SplitLayout,
                               picker: FileSearchModel? = nil, reveal: URL? = nil) -> Bool {
        if pane.tool == .activity {
            guard let activityCenter else { return false }
            readers[pane.id] = ActivityView(center: activityCenter, frame: canvas.bounds)
            return true
        }
        if pane.tool == .files {
            let view = FilesTabView(frame: canvas.bounds)
            readers[pane.id] = view
            view.load = { [weak self, weak view] in
                guard let self, let view else { return }
                let controller = view.controller
                controller.contentStyle = general.contentStyle
                controller.openReference = { [weak self] url, line, shift in
                    guard let self else { return }
                    openReference?(url, line, window, shift != (url.isFileURL && general.useExternal))
                }
                controller.embed(in: view, parent: window)
                controller.showTree(root: pane.directory, in: window, picker: picker, reveal: reveal) { [weak self] url, line, external in
                    guard let self, focusedPaneID == pane.id else { return }
                    openReference?(url, line, window, external)
                }
            }
            return true
        }
        if let file = pane.file {
            let deferred = DeferredFile(file: file, frame: canvas.bounds)
            deferred.position = pane.position
            readers[pane.id] = deferred
            return true
        }
        return makeTerminal(pane, in: canvas, split: split, desk: desk, layout: layout) != nil
    }

    private func showFileIfNeeded(_ id: UUID) {
        guard let placeholder = readers[id] as? DeferredFile else { return }
        placeholder.onFocus = { [weak self] in self?.recordFocus(id) }
        placeholder.load { [weak self, weak placeholder] result in
            guard let self, let placeholder, self.readers[id] === placeholder,
                  !self.closed, self.presentedTabs.contains(id), let parent = placeholder.superview,
                  let tab = self.activeDesk.layout.tab(id), tab.file == placeholder.file else { return }
            let focus = self.focusedPaneID == id && self.window.firstResponder === placeholder
            let view = self.makeReader(tab, placeholder: placeholder, result: result)
            view.autoresizingMask = placeholder.autoresizingMask
            self.readers[id] = view
            parent.replaceSubview(placeholder, with: view)
            parent.needsLayout = true
            (view as? SystemFilePreview)?.setPresented(true)
            if let reader = view as? DocumentPane {
                reader.setPresented(true)
                if let jump = placeholder.jump {
                    reader.jump(to: jump.offset, source: jump.source, focus: focus)
                }
            }
            if focus { self.window.makeFirstResponder(self.readerResponder(id)) }
        }
    }

    // Keep the layout and navigation target even when no editor needs the
    // document any more. A dirty draft always owns its original disk version.
    private func reclaimReader(_ reader: DocumentPane, id: UUID) {
        guard !reader.isSaving, !reader.dirty, !presentedTabs.contains(id), readers[id] === reader,
              let parent = reader.superview else { return }
        let deferred = DeferredFile(file: reader.fileURL, frame: reader.frame)
        deferred.position = reader.readingPosition
        deferred.editing = reader.editing
        deferred.autoresizingMask = reader.autoresizingMask
        deferred.isHidden = reader.isHidden
        readers[id] = deferred
        reader.closeDocument()
        parent.replaceSubview(reader, with: deferred)
    }

    private func makeReader(_ pane: ContentTab, placeholder: DeferredFile,
                            result: Result<FileDocument, Error>) -> NSView {
        let frame = placeholder.frame
        let file = placeholder.file
        if let preview = SystemFilePreview(file: file, result: result, frame: frame, withOpener: true) {
            preview.onFocus = { [weak self] in self?.recordFocus(pane.id) }
            return preview
        }
        do {
            let document = try result.get()
            let line = placeholder.position.map { $0.source ? 1 : nil } ?? pane.line
            let reader = DocumentPane(document: document, frame: frame, host: codeHost,
                                      isMarkdown: pane.isMarkdown, line: line, resumeEditing: placeholder.editing)
            reader.onChange = { [weak self, weak reader] in
                guard let self, let reader, self.readers[pane.id] === reader else { return }
                let edited = reader.dirty || reader.isSaving
                guard self.editedTabs.contains(pane.id) != edited else { return }
                if edited { self.editedTabs.insert(pane.id) } else { self.editedTabs.remove(pane.id) }
                self.window.isDocumentEdited = !self.editedTabs.isEmpty
                if !self.closed { self.renderNavigation(revealSelection: false) }
            }
            reader.canSaveCopy = { [weak self, weak reader] url in
                guard let self, let reader, self.readers[pane.id] === reader,
                      let desk = self.owningDesk(of: pane.id) else { return false }
                return !desk.layout.contents.contains {
                    $0.id != pane.id && ($0.file == url || (self.readers[$0.id] as? DocumentPane)?.pendingCopyURL == url)
                }
            }
            reader.onSavedCopy = { [weak self, weak reader] copy in
                guard let self, let reader, self.readers[pane.id] === reader else { return }
                self.retargetFile(pane.id, to: copy.url)
            }
            reader.onReclaim = { [weak self] in self?.reclaimReader($0, id: pane.id) }
            reader.onFocus = { [weak self] in self?.recordFocus(pane.id) }
            reader.ownsFocus = { [weak self] in self?.focusedPaneID == pane.id }
            reader.onEditLocation = { [weak self, weak reader] offset, source in
                self?.trail.lastEdit = NavigationPoint(id:pane.id, file:reader?.fileURL, offset:offset, source:source)
            }
            reader.openReference = { [weak self] in self?.open($0, from: pane.id, externally: $1) }
            reader.contentStyle = general.contentStyle
            if let position = placeholder.position { reader.restore(position) }
            return reader
        } catch {
            let failure = FileLoadFailure(file: file, frame: frame, error: error)
            failure.onFocus = { [weak self] in self?.recordFocus(pane.id) }
            return failure
        }
    }

    private func owningDesk(of id: UUID) -> DeskState? {
        if let location = paneLocation(id) { return state.workspaces[location.workspace].desks[location.tab] }
        return archived.values.lazy.flatMap(\.desks).first { $0.layout.tab(id) != nil }
    }

    // Resolve by stable tab ID after the write: the tab may have moved or its
    // workspace may have been archived while the save was in flight.
    private func retargetFile(_ id: UUID, to url: URL) {
        guard let desk = owningDesk(of: id), var tab = desk.layout.tab(id) else { return }
        tab.file = url
        tab.directory = url.deletingLastPathComponent()
        tab.line = nil
        tab.position = nil
        if !replaceContent(tab) {
            guard let key = archived.first(where: { $0.value.desks.contains { $0.id == desk.id } })?.key,
                  let index = archived[key]?.desks.firstIndex(where: { $0.id == desk.id }) else { return }
            archived[key]?.desks[index].layout = desk.layout.mappingTabs { $0.id == id ? tab : $0 }
        }
        resolvedFiles[id] = nil
        trail.savedCopy(url, for: id)
        updateNavigation(revealSelection: false)
        didChange?()
    }

    private func makeTerminal(_ pane: ContentTab, in canvas: NSView, split: Bool, desk: UUID, layout: SplitLayout,
                              spawn: TerminalLaunch? = nil) -> TerminalView? {
        let terminal = TerminalView(frame: canvas.bounds)
        terminal.isHidden = true
        canvas.addSubview(terminal)
        terminal.launch = spawn
        var command = spawn == nil ? shellCommand : #""$NOMOO_CLI_PATH" __terminal_exec"#
        if general.privacy.saveTerminalOutput, let id = pane.historyID, let historyStore {
            command = terminal.restoreCommand(from: historyStore, id: id, shellCommand: shellCommand) ?? command
        }
        var zshDirectory: URL?
        if spawn == nil, shellCommand == nil, let historyStore,
           let shell = getpwuid(getuid())?.pointee.pw_shell,
           URL(fileURLWithPath: String(cString: shell)).lastPathComponent == "zsh" {
            do { zshDirectory = try historyStore.prepareZsh(pane.historyID ?? pane.id) }
            catch { NSLog("Could not prepare Nomoo zsh history: %@", error.localizedDescription) }
        }
        guard let workspace = state.workspaces.first(where: { $0.desks.contains { $0.id == desk } }),
              let leaf = layout.containing(pane.id) else {
            terminal.removeFromSuperview()
            return nil
        }
        let directory = WorkspaceState.usableDirectory(pane.directory) ? pane.directory :
            workspace.availableRoot ?? FileManager.default.homeDirectoryForCurrentUser
        terminal.workspaceRoot = workspace.rootDirectory
        let context = TerminalContext(window: state.id, workspace: workspace.id, desk: desk, pane: leaf.id,
                                      tab: pane.id, rootDirectory:workspace.rootDirectory)
        guard terminal.start(engine: engine, command: command, directory: directory,
                             paneID: pane.id, socketPath: socketPath, split: split, zshDirectory: zshDirectory, context: context) else {
            terminal.removeFromSuperview()
            return nil
        }
        terminal.setPresented(false, focused: false)
        terminal.inputBegan = { [weak self] in self?.consumeUnread(pane.id) }
        terminal.focusChanged = { [weak self] in self?.recordFocus(pane.id) }
        terminal.closeRequested = { [weak self] in self?.closePane(pane.id, confirm: $0) }
        if general.fontSize > 0 { applyFont(terminal) }
        terminal.titleChanged = { [weak self] in
            guard let self, !self.closed, !self.titleRefreshPending, self.general.titleMode != .fixed,
                  self.paneLocation(pane.id) != nil else { return }
            // Some TUIs emit titles for every progress tick. Batch all surfaces in this window.
            self.titleRefreshPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, !self.closed else { return }
                self.titleRefreshPending = false
                self.titleUpdated?()
                self.updateNavigation(revealSelection: false)
            }
        }
        terminal.referenceDirectory = directory
        terminal.openFile = { [weak self] in self?.open($0, from: pane.id, externally: $1) }
        terminals[pane.id] = terminal
        return terminal
    }

    func contentView(for id: UUID) -> NSView? {
        (terminals[id] as NSView?) ?? readers[id]
    }

    func recordRatio(_ id: UUID, deskID: UUID, ratio: Double) {
        codeHost.schedule()
        for workspaceIndex in state.workspaces.indices {
            if let index = state.workspaces[workspaceIndex].desks.firstIndex(where: { $0.id == deskID }) {
                let layout = state.workspaces[workspaceIndex].desks[index].layout
                state.workspaces[workspaceIndex].desks[index].layout = layout.updatingRatio(id, to: ratio)
                didChange?()
                return
            }
        }
    }

    private func recordFocus(_ id: UUID) {
        guard !maintainingFocus, presentedDesk == activeDesk.id, activeDesk.layout.panes.contains(where: { $0.selected == id }) else { return }
        guard activeDesk.focus != id || selectedBranch != nil || unread.contains(id) else { return }
        selectedBranch = nil
        let changed = activeDesk.focus != id
        state.workspaces[workspaceIndex].desks[deskIndex].focus = id
        maintainingFocus = true
        consumeUnread(id)
        maintainingFocus = false
        updateVisibility()
        renderNavigation()
        if changed { didChange?() }
    }

    private func open(_ reference: String, from id: UUID, externally: Bool) {
        guard let location = paneLocation(id), let openReference else { return }
        let directory = terminals[id]?.workingDirectory ?? location.pane.file?.deletingLastPathComponent() ?? location.pane.directory
        var destination = FileReference.destination(reference, relativeTo:directory)
        if destination == nil, terminals[id] != nil, !reference.hasPrefix("/"), !reference.hasPrefix("~"),
           !reference.contains("://"), let root = state.workspaces[location.workspace].rootDirectory {
            destination = FileReference.destination(reference, relativeTo:root)
        }
        if destination == nil, terminals[id] != nil, let token = FileReference.selectedReference(reference) {
            let root = state.workspaces[location.workspace].rootDirectory
            let finder = ReferenceFinder(directory, workspaceRoot: root)
            destination = FileReference.destination(token, relativeTo: directory)
            if destination == nil, let exact = finder.selectedTarget(token) {
                destination = FileReference.destination(exact, relativeTo: directory)
            }
            if destination == nil, FileReference.searchSeed(token) != nil {
                guard focusedPaneID == id || focusPane(id) else { return }
                showJump(recent:false, reference:token, externally:externally)
                return
            }
        }
        guard let file = destination else {
            NSSound.beep()
            return
        }
        guard focusedPaneID == id || focusPane(id) else { return }
        openReference(file.url, file.line, window, externally != (file.url.isFileURL && general.useExternal))
    }

    func tabState(_ id: UUID, visible: Bool) -> SidebarCell.State {
        guard visible else { return .unselected }
        return window.isKeyWindow && focusedPaneID == id ? .active : .selected
    }

    private(set) var paneHints: [(title:String, tip:String)] = []

    private func refreshButtonHints() {
        let controls = Self.controls
        for (button, control) in zip(root.buttons, controls) {
            button.setAccessibilityLabel(control.1)
            button.toolTip = NomooShortcuts.tooltip(control.1, control.0)
        }
        paneHints = controls.suffix(3).map { key, title, _, _ in
            let label = key == "newTab" ? localized("New Tab in Pane") : title
            return (label, NomooShortcuts.tooltip(label, key))
        }
        root.activity.toolTip = NomooShortcuts.tooltip(localized("Activity"), "showActivity")
        root.history.toolTip = NomooShortcuts.tooltip(localized("Workspace History"), "showHistory")
        root.settings.toolTip = NomooShortcuts.tooltip(localized("Settings…"), "showSettings")
    }

    private func updateFooterKeys() {
        root.showFooterKeys(settings: hint(for: "showSettings"), history: hint(for: "showHistory"),
                            activity: hint(for: "showActivity"))
    }

    @objc private func shortcutsChanged() {
        updateFooterKeys()
        refreshButtonHints()
        activeTerminal?.searchBar?.refreshLabels()
        navigation.invalidate()
        updateNavigation(revealSelection:false)
    }

    func refreshLanguage() {
        sidebar.setAccessibilityLabel(localized("Workspaces"))
        tabBar.setAccessibilityLabel(localized("Tabs"))
        root.refreshLanguage()
        configureFooter()
        for reader in readers.values {
            if let activity = reader as? ActivityView { activity.refreshLanguage() }
            else if let files = reader as? FilesTabView { files.controller.refreshLanguage() }
            else if let failure = reader as? FileLoadFailure { failure.refreshLanguage() }
            else if let preview = reader as? FilePreview { preview.opener?.refreshLanguage() }
            else { (reader as? DocumentPane)?.refreshLanguage() }
        }
        var seen = Set<ObjectIdentifier>()
        for view in Array(terminals.values.map { $0 as NSView }) + Array(readers.values) {
            guard let container = view.superview as? SplitTarget,
                  seen.insert(ObjectIdentifier(container)).inserted else { continue }
            container.strip?.refreshLanguage()
        }
        tabBar.refreshLanguage()
        shortcutsChanged()
    }

    private func sidebarForDesk(_ desk: DeskState) -> DeskSidebar {
        DeskSidebar(desk, unread: unread, autoCollapse: general.autoCollapseSingleVisibleTab,
                    inlineSingle: general.inlineSingleVisibleTab)
    }

    private let titles = WorkspaceTitles()

    func deskTitle(_ desk: DeskState, index: Int) -> String {
        desk.title ?? titles.deskNames[desk.id] ?? localized("Desk") + " \(index + 1)"
    }

    private func updateNavigation(revealSelection: Bool = true) {
        titles.refresh(&state.workspaces, mode: general.titleMode) { terminals[$0] }
        renderNavigation(revealSelection: revealSelection)
    }

    private func sidebarSnapshot(displayed: Set<UUID>) -> SidebarSnapshot {
        var rows = [SidebarRow]()
        var workspaceRows: Range<Int>?
        var deskRows: Range<Int>?
        // Number the actual sidebar destinations in display order, independent of scroll position.
        var sidebarKeys = NomooShortcuts.sidebarKeys.makeIterator()
        for (index, item) in state.workspaces.enumerated() {
            let workspaceStart = rows.count
            defer {
                if item.id == state.selectedWorkspace { workspaceRows = workspaceStart..<rows.count }
            }
            rows.append(SidebarRow(workspace: index, id: item.id, title: item.name, status: item.status,
                                   kind: .workspace, unreadCount: collapsed.contains(item.id) ? item.desks.reduce(0) { sum, desk in sum + desk.layout.contents.filter { unread.contains($0.id) }.count } : 0,
                                   expanded: !collapsed.contains(item.id), active: item.id == state.selectedWorkspace,
                                   switchKey: index < 9 ? "workspace\(index+1)" : nil,
                                   rootDirectory:item.rootDirectory))
            guard !collapsed.contains(item.id) else { continue }
            for (offset, desk) in item.desks.enumerated() {
                let deskStart = rows.count
                defer {
                    if desk.id == presentedDesk { deskRows = deskStart..<rows.count }
                }
                let display = sidebarForDesk(desk)
                // Forget only expired overrides. A label, focus or title refresh
                // should never undo an explicit expansion of a single visible tab.
                if desk.sidebarCollapsed == false && (!display.autoCollapseApplies || display.collapsed) {
                    state.workspaces[index].desks[offset].sidebarCollapsed = nil
                }
                if desk.showsRegularTabs == true && !display.showsRegular {
                    state.workspaces[index].desks[offset].showsRegularTabs = nil
                }
                let singleTab = display.inlineTab.map { tab in
                    let caption = visibleCaption(tab)
                    return SidebarInlineTab(id: tab.id, title: caption.title, fullTitle: caption.original ?? caption.title,
                                     status: tab.status)
                }
                rows.append(SidebarRow(workspace: index, id: desk.id, title: deskTitle(desk, index: offset),
                                       status: desk.status, kind: .desk(expanded: !display.collapsed),
                                       unreadCount: display.collapsed ? display.unreadCount : 0, singleTab: singleTab,
                                       regularTabCount: display.regularCount, showsRegularTabs: display.showsRegular,
                                       active: desk.id == presentedDesk,
                                       switchKey: display.collapsed ? sidebarKeys.next() : nil))
                for tab in display.listed {
                    let hasUnread = unread.contains(tab.id)
                    let caption = visibleCaption(tab)
                    rows.append(SidebarRow(workspace: index, id: tab.id, title: caption.title, status: tab.status,
                                           kind: .tab(tab.kind), unreadCount: hasUnread ? 1 : 0,
                                           tabState: tabState(tab.id, visible: displayed.contains(tab.id)),
                                           switchKey: sidebarKeys.next(), originalTitle: caption.original))
                }
            }
        }
        let desk = activeDesk
        let activePath = [state.selectedWorkspace, desk.id, desk.focus]
        let branch = selectedBranch.flatMap { id in rows.firstIndex { $0.id == id && activePath.contains(id) } }
        let selected = branch ?? rows.lastIndex(where: { activePath.contains($0.id) })
        return SidebarSnapshot(rows: rows, workspaceRows: workspaceRows, deskRows: deskRows, selected: selected)
    }

    private func renderNavigation(revealSelection: Bool = true) {
        noteVisit()
        let sidebarChanged = sidebar.isHidden == state.sidebarVisible
        if sidebarChanged { sidebar.isHidden = !state.sidebarVisible }
        let desk = activeDesk
        let panels = desk.layout.panes
        let displayed = Set(panels.map(\.selected))
        navigation.apply(sidebarSnapshot(displayed: displayed), revealSelection: revealSelection)
        for group in panels {
            let view = (terminals[group.selected] as NSView?) ?? readers[group.selected]
            if let container = view?.superview as? SplitTarget {
                container.showHeader(panels.count > 1)
                if panels.count > 1 {
                    container.updateActionHints(paneHints, focused: group.selected == focusedPaneID)
                    container.strip?.refresh(group.tabs, selected: group.selected, owner: self)
                }
            }
        }
        let workspace = state.workspaces[workspaceIndex]
        let showTabs = panels.count == 1
        if sidebarChanged || tabBar.isHidden == showTabs {
            tabBar.isHidden = !showTabs
            root.needsLayout = true
        }
        if showTabs, let group = panels.first {
            tabBar.refresh(group.tabs, selected: group.selected, owner: self)
        }
        root.layoutSubtreeIfNeeded()
        let title = "\(workspace.name) — \(NomooProfile.current.name)"
        if window.title != title { window.title = title }
    }

    private func updateVisibility() {
        let visible = Set(presentedDesk == activeDesk.id ? activeDesk.layout.panes.map(\.selected) : [])
        for id in presentedTabs.subtracting(visible) {
            (readers[id] as? DeferredFile)?.cancel()
            (readers[id] as? DocumentPane)?.setPresented(false)
            (readers[id] as? ActivityView)?.setPresented(false)
            (readers[id] as? FilesTabView)?.setPresented(false)
            (readers[id] as? SystemFilePreview)?.setPresented(false)
            terminals[id]?.setPresented(false, focused: false)
        }
        for id in visible.subtracting(presentedTabs) {
            showFileIfNeeded(id)
            (readers[id] as? DocumentPane)?.setPresented(true)
            (readers[id] as? ActivityView)?.setPresented(true)
            (readers[id] as? FilesTabView)?.setPresented(true)
            (readers[id] as? SystemFilePreview)?.setPresented(true)
        }
        presentedTabs = visible
        if focusedDocument?.codeView == nil { codeHost.cancelFocus() }
        codeHost.schedule()
        for id in visible {
            guard let terminal = terminals[id] else { continue }
            if terminal.searchBar != nil && id != focusedPaneID { terminal.dismissSearch() }
            terminal.setPresented(true, focused: window.isKeyWindow && window.firstResponder === terminal)
            terminal.updateGeometry()
        }
    }

    private func replaceContent(_ pane: ContentTab) -> Bool {
        let id = pane.id
        guard let position = paneLocation(id) else { return false }
        let layout = state.workspaces[position.workspace].desks[position.tab].layout
        guard var group = layout.containing(id), let index = group.tabs.firstIndex(where: { $0.id == id }) else { return false }
        group.tabs[index] = pane
        guard let updated = layout.replacing(id, with: .terminal(group)) else { return false }
        state.workspaces[position.workspace].desks[position.tab].layout = updated
        return true
    }

    func isLoaded(_ id: UUID) -> Bool { terminals[id] != nil || readers[id] != nil }

    func hasInputFocus(_ id: UUID) -> Bool {
        guard window.isKeyWindow, let responder = window.firstResponder as? NSView,
              let view = (terminals[id] as NSView?) ?? readers[id] else { return false }
        if responder === view || responder.isDescendant(of: view) { return true }
        // Source editors share a single responder outside their pane views.
        guard let editor = (view as? DocumentPane)?.codeView, presentedTabs.contains(id),
              focusedPaneID == id else { return false }
        return responder === editor || responder.isDescendant(of: editor)
    }

    func terminal(for id: UUID) -> TerminalView? { terminals[id] }
    func isUnread(_ id: UUID) -> Bool { unread.contains(id) }

    func updateItem(_ id: UUID, title: String?, status: String?, metadata: [String: String]? = nil,
                    root: URL? = nil, clearRoot: Bool = false) -> Bool {
        if root != nil || clearRoot {
            guard let i = state.workspaces.firstIndex(where: { $0.id == id }),
                  !(root != nil && clearRoot), root.map(WorkspaceState.usableDirectory) ?? true else { return false }
            state.workspaces[i].rootDirectory = root
            for desk in state.workspaces[i].desks {
                for tab in desk.layout.contents { terminals[tab.id]?.workspaceRoot = root }
            }
        }
        var previous: String?
        if let i = state.workspaces.firstIndex(where: { $0.id == id }) {
            previous = state.workspaces[i].status
            if let title {
                state.workspaces[i].automaticName = title.isEmpty
                if !title.isEmpty { state.workspaces[i].name = title }
            }
            if let status { state.workspaces[i].status = status.isEmpty ? nil : status }
            if let metadata { state.workspaces[i].metadata = metadata }
        } else if let w = state.workspaces.firstIndex(where: { $0.desks.contains { $0.id == id } }),
                  let t = state.workspaces[w].desks.firstIndex(where: { $0.id == id }) {
            previous = state.workspaces[w].desks[t].status
            if let title { state.workspaces[w].desks[t].title = title.isEmpty ? nil : title }
            if let status { state.workspaces[w].desks[t].status = status.isEmpty ? nil : status }
            if let metadata { state.workspaces[w].desks[t].metadata = metadata }
        } else if let position = paneLocation(id) {
            var pane = position.pane
            previous = pane.status
            if let title {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                pane.title = trimmed.isEmpty ? nil : trimmed
            }
            if let status { pane.status = status.isEmpty ? nil : status }
            if let metadata { pane.metadata = metadata }
            guard replaceContent(pane) else { return false }
        } else { return false }
        if let status, status != (previous ?? "") { statusChanged?(id) }
        if title != nil || root != nil || clearRoot { updateNavigation(revealSelection: false) }
        else { renderNavigation(revealSelection: false) }
        didChange?()
        return true
    }

    func toggleBranch(_ id: UUID) {
        if !collapsed.insert(id).inserted { collapsed.remove(id) }
        renderNavigation(revealSelection: false)
        didChange?()
    }

    enum DeskToggle { case disclosure, regularTabs }

    func toggleDesk(_ id: UUID, _ control: DeskToggle) {
        guard let w = state.workspaces.firstIndex(where: { $0.desks.contains { $0.id == id } }),
              let d = state.workspaces[w].desks.firstIndex(where: { $0.id == id }) else { return }
        let desk = state.workspaces[w].desks[d]
        let display = sidebarForDesk(desk)
        let expanded: Bool? = display.autoCollapseApplies ? false : nil
        switch control {
        case .disclosure:
            state.workspaces[w].desks[d].sidebarCollapsed = display.collapsed ? expanded : true
            state.workspaces[w].desks[d].showsRegularTabs = nil
        case .regularTabs:
            guard display.regularCount > 0 else { return }
            state.workspaces[w].desks[d].sidebarCollapsed = expanded
            state.workspaces[w].desks[d].showsRegularTabs = display.showsRegular ? nil : true
        }
        renderNavigation(revealSelection: false)
        didChange?()
    }

    func addChild(to id: UUID) {
        if deferForFilePanel({ $0.addChild(to: id) }) { return }
        if let index = state.workspaces.firstIndex(where: { $0.id == id }) {
            selectWorkspace(at:index)
            guard state.selectedWorkspace == id else { return }
            collapsed.remove(id)
            _ = newDesk()
        } else if focusDesk(id) {
            collapsed.remove(state.selectedWorkspace)
            _ = newTab()
        }
    }

    func showStatus(_ id: UUID, from button: NSButton) {
        itemMenu(id, quick:true)?.popUp(positioning:nil, at:NSPoint(x:0,y:button.bounds.minY), in:button)
    }

    // Resolve by identity even when the sidebar branch is folded or reordered during menu tracking.
    func chooseRoot(for id: UUID? = nil) {
        if id == nil, deferForFilePanel({ $0.chooseRoot() }) { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.title = localized(id == nil ? "New Workspace from Folder…" : "Set Root Directory…")
        if let id, let workspace = state.workspaces.first(where: { $0.id == id }) {
            panel.directoryURL = workspace.availableRoot ?? sourceDirectory(workspace)
        } else { panel.directoryURL = currentDirectory }
        panel.beginSheetModal(for:window) { [weak self] result in
            guard let self, !self.closed, result == .OK, let url = panel.url else { return }
            if let id {
                self.setRoot(url, for:id)
            } else if self.newWorkspace(directory:url, root:url) == nil {
                NSSound.beep()
            }
        }
    }

    private func sourceDirectory(_ workspace:WorkspaceState) -> URL? {
        guard let desk = workspace.desks.first(where: { $0.id == workspace.selectedDesk }),
              let tab = desk.layout.contents.first(where: { $0.id == desk.focus }) else { return nil }
        return tab.file?.deletingLastPathComponent() ?? directory(for: tab)
    }

    private func setRoot(_ url:URL?, for id:UUID) {
        guard !closed, !shutdownPending else { return }
        if !updateItem(id,title:nil,status:nil,root:url,clearRoot:url == nil) {
            let alert = NomooAlert()
            alert.messageText = localized("Root directory unavailable")
            alert.informativeText = url?.path ?? ""
            alert.beginSheetModal(for:window)
        }
    }

    func itemMenu(_ id: UUID, quick: Bool = false) -> NSMenu? {
        let tab = paneLocation(id)?.pane
        let workspace = state.workspaces.first { $0.id == id }
        let desk = state.workspaces.lazy.flatMap(\.desks).first { $0.id == id }
        guard tab != nil || workspace != nil || desk != nil else { return nil }
        let kind: CoreKind = tab != nil ? .tab : workspace != nil ? .workspace : .desk
        let status = tab?.status ?? workspace?.status ?? desk?.status
        let title = tab.map(displayTitle) ?? workspace?.name ?? desk?.title ?? titles.deskNames[id] ?? localized("Desk")
        let menu = NSMenu()
        let choices = quick ? menu : NSMenu()
        for preset in StatusAppearance.presets {
            let option = choices.actionItem(preset.label, preset.symbol) { [weak self] in
                _ = self?.updateItem(id, title:nil, status:preset.key)
            }
            option.state = status?.lowercased() == preset.key ? .on : .off
        }
        choices.addItem(.separator())
        choices.actionItem(localized("Custom…"), "pencil") { [weak self] in
            self?.customStatus(id, title:title, status:status)
        }
        if status != nil {
            choices.actionItem(localized("Clear status"),"minus.circle") { [weak self] in
                _ = self?.updateItem(id,title:nil,status:"")
            }
        }
        if quick { return menu }
        let isCurrent = id == state.selectedWorkspace || id == activeDesk.id || id == focusedPaneID
        func key(_ action: String) -> String? { isCurrent ? action : nil }
        if let workspace {
            menu.actionItem(localized("Explain Workspace Directory…"),"info.circle") { [weak self] in
                self?.explainRoot(id)
            }
            let hasRoot = workspace.rootDirectory != nil
            menu.actionItem(localized(hasRoot ? "Change Root Directory…" : "Set Root Directory…"),"folder", key("setRoot")) { [weak self] in
                self?.chooseRoot(for:id)
            }
            let source = sourceDirectory(workspace)
            let current = menu.actionItem(localized("Use Current Directory"),"folder.badge.plus") { [weak self] in
                if let source { self?.setRoot(source, for:id) }
            }
            current.toolTip = source?.path
            if source.map(WorkspaceState.usableDirectory) != true { current.action = nil }
            if let root = workspace.rootDirectory {
                let reveal = menu.actionItem(localized("Show Root in Finder"),"magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([root])
                }
                reveal.toolTip = root.path
                if workspace.availableRoot == nil { reveal.action = nil }
                menu.actionItem(localized("Remove Root Directory Association"),"folder.badge.minus") { [weak self] in
                    self?.setRoot(nil, for:id)
                }
            }
            menu.addItem(.separator())
        }
        if let desk {
            let display = sidebarForDesk(desk)
            if let only = display.inlineTab {
                let tabItem = menu.addItem(withTitle: localized("Tab") + " · " + displayTitle(only), action: nil, keyEquivalent: "")
                tabItem.image = NSImage(systemSymbolName: SidebarCell.symbol(for: only.kind), accessibilityDescription: nil)
                tabItem.submenu = itemMenu(only.id)
            }
            menu.actionItem(localized(display.collapsed ? "Expand Desk" : "Collapse Desk"),
                            display.collapsed ? "chevron.right" : "chevron.down", key("toggleDeskDisclosure")) { [weak self] in
                self?.toggleDesk(id, .disclosure)
            }
            if display.regularCount > 0 {
                menu.actionItem(localized(display.showsRegular ? "Hide Regular Tabs" : "Show Regular Tabs"),
                                display.showsRegular ? "minus" : "plus", key("toggleDesk")) { [weak self] in
                    self?.toggleDesk(id, .regularTabs)
                }
            }
        }
        if tab != nil {
            menu.actionItem(localized("New Tab in Pane"), "plus", key("newTab")) { [weak self] in
                guard let self, self.prepareTab(id), self.focusPane(id) else { return }
                _ = self.newTab()
            }
            for (label, symbol, axis) in [("Split Right","rectangle.split.2x1",SplitAxis.sideBySide),
                                          ("Split Down","rectangle.split.1x2",.stacked)] {
                menu.actionItem(localized(label),symbol,key(axis == .sideBySide ? "splitRight" : "splitDown")) { [weak self] in
                    if self?.prepareTab(id) == true { _ = self?.split(axis,target:id) }
                }
            }
        } else {
            menu.actionItem(localized(workspace == nil ? "New Tab" : "New Desk"), "plus", key(workspace == nil ? "newTab" : "newDesk")) { [weak self] in
                self?.addChild(to:id)
            }
        }
        menu.addItem(.separator())
        let rename = workspace != nil ? "renameWorkspace" : desk != nil ? "renameDesk" : "renameTab"
        menu.actionItem(localized("Rename"),"pencil",key(rename)) { [weak self] in self?.renameTab(id) }
        let automatic = menu.actionItem(localized("Use Automatic Title"), "arrow.counterclockwise") { [weak self] in
            _ = self?.updateItem(id, title: "", status: nil)
        }
        if workspace?.manualTitle == nil && desk?.title == nil && tab?.title == nil {
            automatic.state = .on
            automatic.action = nil
        }
        let statusMenu = menu.addItem(withTitle:localized("Status"),action:nil,keyEquivalent:"")
        statusMenu.image = NSImage(systemSymbolName:"circle.dotted",accessibilityDescription:nil)
        statusMenu.submenu = choices
        if id == focusedPaneID { NomooShortcuts.apply("tabStatus",to:statusMenu) }
        if tab != nil {
            if unread.contains(id) {
                menu.actionItem(localized("Mark as read"),"checkmark") { [weak self] in self?.markRead?(id) }
            }
            menu.actionItem(localized("Send notification…"),"bell",key("sendNotice")) { [weak self] in self?.sendNotice?(id) }
        }
        menu.actionItem(localized("Copy ID"),"doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(kind.id(id),forType:.string)
        }
        menu.addItem(.separator())
        let close = workspace != nil ? "closeWorkspace" : desk != nil ? "deleteDesk" : "closeFocusedItem"
        menu.actionItem(localized(desk == nil ? "Close" : "Delete Desk"), "xmark", key(close)) { [weak self] in self?.closeItem(id) }
        return menu
    }

    private func customStatus(_ id: UUID, title:String, status:String?) {
        guard window.attachedSheet == nil else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = status ?? ""
        field.placeholderString = localized("Clear to reset")
        let alert = NomooAlert()
        alert.messageText = localized("Edit Status")
        alert.informativeText = title
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: localized("Save"))
        alert.addCancelButton("Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let value = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            guard value.count <= 40, value.rangeOfCharacter(from:.controlCharacters) == nil else {
                NSSound.beep()
                return
            }
            _ = self?.updateItem(id, title:nil, status:value)
        }
    }

    func closeItem(_ id:UUID) {
        guard !shutdownPending else { return }
        if state.workspaces.contains(where: { $0.id == id }) { closeWorkspace(id) }
        else if let workspace = state.workspaces.first(where: { $0.desks.contains { $0.id == id } }),
                let item = workspace.desks.first(where: { $0.id == id }) {
            let consequence = workspace.desks.count == 1
                ? localized(" The empty workspace will also be removed without archiving it.") : ""
            if closure.confirmRemoval(localized("Delete"), name: item.title ?? titles.deskNames[item.id] ?? localized("Desk"),
                              detail: localized("This desk and all its tabs will be removed. Running sessions will end.") + consequence) {
                deleteDesk(item.id)
            }
        } else { closePane(id, confirm:true) }
    }

    @objc func paneAction(_ button: NSButton) {
        guard let id = (button.superview as? SplitTarget)?.target else { return }
        switch button.tag {
        case 0: split(.sideBySide, target: id)
        case 1: split(.stacked, target: id)
        default: if focusPane(id) { newTab() }
        }
    }

    func reorderWorkspace(from: Int, to index: Int) {
        let entry = state.workspaces.remove(at: from)
        state.workspaces.insert(entry, at: index)
        updateNavigation()
        didChange?()
    }

    func moveDesk(_ id: UUID, to destination: UUID, at index: Int) -> Bool {
        guard acceptsTabDrag,
              let workspace = state.workspaces.first(where: { $0.id == destination }),
              (0...workspace.desks.count).contains(index) else { return false }
        let before = index < workspace.desks.count ? workspace.desks[index].id : nil
        let local = workspace.desks.contains { $0.id == id }
        if !local, destination != state.selectedWorkspace, allowClose?() == false { return false }
        // Resolve indices after any file-panel confirmation.
        guard acceptsTabDrag, let to = state.workspaces.firstIndex(where: { $0.id == destination }),
              let from = state.workspaces.firstIndex(where: { $0.desks.contains { $0.id == id } }),
              let source = state.workspaces[from].desks.firstIndex(where: { $0.id == id }) else { return false }
        if from == to {
            guard source != index, state.workspaces[to].desks.indices.contains(index) else { return false }
            let entry = state.workspaces[from].desks.remove(at: source)
            state.workspaces[to].desks.insert(entry, at: index)
            updateNavigation()
        } else {
            let entry = state.workspaces[from].desks[source]
            let desks = state.workspaces[to].desks
            let target = before.flatMap { next in desks.firstIndex { $0.id == next } } ?? desks.count
            guard prepareTab(entry.focus) else { return false }
            state.workspaces[to].desks.insert(entry, at: target)
            state.workspaces[to].selectedDesk = id
            state.selectedWorkspace = destination
            collapsed.remove(destination)
            for tab in entry.layout.contents { terminals[tab.id]?.workspaceRoot = state.workspaces[to].rootDirectory }
            removeSourceDesk(workspace: from, index: source)
            _ = showSelectedDesk()
        }
        didChange?()
        return true
    }

    private func removeSourceDesk(workspace: Int, index: Int, successor: UUID? = nil) {
        let removed = state.workspaces[workspace].desks.remove(at: index)
        let remaining = state.workspaces[workspace].desks
        if remaining.isEmpty {
            collapsed.remove(state.removeWorkspace(at: workspace).id)
        } else if state.workspaces[workspace].selectedDesk == removed.id {
            state.workspaces[workspace].selectedDesk = successor ?? remaining[min(index, remaining.count - 1)].id
        }
    }

    func selectSidebarRow(_ item: SidebarRow, selectingBranch: Bool = true) {
        guard state.workspaces.indices.contains(item.workspace) else { return }
        if item.workspace != workspaceIndex, deferForFilePanel({ owner in
            guard let current = owner.navigation.rows.first(where: { $0.id == item.id }) else {
                owner.updateNavigation()
                return
            }
            owner.selectSidebarRow(current, selectingBranch: selectingBranch)
        }) { return }
        switch item.kind {
        case .workspace:
            selectWorkspace(at: item.workspace)
            if selectingBranch, state.selectedWorkspace == item.id { selectedBranch = item.id; updateNavigation() }
        case .desk:
            if focusDesk(item.id), selectingBranch { selectedBranch = item.id }
            if selectingBranch { updateNavigation() }
        case .tab:
            if !prepareTab(item.id) || !focusPane(item.id) { updateNavigation() }
        }
    }

    func tabDrag(_ active: Bool) {
        root.draggingTab = active
        if !active { navigation.list.showNewDeskDrop = false }
        codeHost.setDraggingTab(active)
    }

    func dragSource(_ info: NSDraggingInfo) -> UUID? {
        guard (info.draggingSource as? NSTableView === navigation.list || (info.draggingSource as? TabHeader)?.owner === self),
              let raw = info.draggingPasteboard.string(forType: dragType), let id = UUID(uuidString: raw),
              hasTab(id) else { return nil }
        return id
    }

    func dropAnchor(for source: UUID, onto target: UUID, merge: Bool) -> UUID? {
        if source != target { return target }
        guard !merge, let position = paneLocation(source) else { return nil }
        let desk = state.workspaces[position.workspace].desks[position.tab]
        // A pane is addressed by its selected tab. Splitting that tab out
        // needs an anchor that survives its removal from the pane.
        return desk.layout.containing(source)?.tabs.first(where: { $0.id != source })?.id
    }

    func paneDropAnchor(for source: UUID, onto target: UUID, split: SplitAxis?) -> UUID? {
        guard acceptsTabDrag, let from = paneLocation(source),
              let anchor = dropAnchor(for: source, onto: target, merge: split == nil) else { return nil }
        let layout = activeDesk.layout
        guard let split else {
            return layout.containing(target)?.tabs.contains(where: { $0.id == source }) == false ? anchor : nil
        }
        // Removing the source can collapse a split and enlarge the target.
        // Check the resulting tree, not the size of the current pane.
        guard let base = layout.replacing(source, with: nil), let group = base.containing(anchor),
              let result = base.replacing(anchor, with: .splitting(group, adding: from.pane, axis: split,
                                                                  before: false, share: 0.5)),
              result.fits(in: content.bounds.size) else { return nil }
        return anchor
    }

    var acceptsTabDrag: Bool {
        !shutdownPending && !closed && !closingWindow && !layoutCommitInProgress() &&
            window.attachedSheet == nil && NSApp.modalWindow == nil &&
            (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
    }

    // A save prompt may run a nested event loop. Look up both positions
    // again after it returns, before using indices or changing the layout.
    private func beginDrop(onto target: UUID) -> Bool {
        guard acceptsTabDrag, let location = paneLocation(target) else { return false }
        return location.workspace == workspaceIndex || (allowClose?() != false && acceptsTabDrag)
    }

    func canDetachTab(_ source: UUID) -> Bool {
        guard acceptsTabDrag, let from = paneLocation(source) else { return false }
        return state.workspaces[from.workspace].desks[from.tab].layout.contents.count > 1
    }

    func detachTabToNewDesk(_ source: UUID) -> Bool {
        guard beginDrop(onto: source), let from = paneLocation(source),
              let remainder = state.workspaces[from.workspace].desks[from.tab].layout.replacing(source, with: nil),
              prepareTab(source) else { return false }
        let original = state.workspaces[from.workspace].desks[from.tab]
        let destination = DeskState(pane: from.pane)
        // The existing view will be reparented by refreshLayouts. Building
        // this Desk normally would start another session for the same tab.
        canvases[destination.id] = makeCanvas()
        updateSourceDesk(workspace: from.workspace, index: from.tab, removing: source, remainder: remainder)
        state.workspaces[from.workspace].desks.append(destination)
        state.workspaces[from.workspace].selectedDesk = destination.id
        state.selectedWorkspace = state.workspaces[from.workspace].id
        collapsed.remove(state.selectedWorkspace)
        refreshLayouts([original.id, destination.id], background: false)
        return true
    }

    private func updateSourceDesk(workspace: Int, index: Int, removing source: UUID, remainder: SplitLayout) {
        state.workspaces[workspace].desks[index].layout = remainder
        if state.workspaces[workspace].desks[index].focus == source {
            state.workspaces[workspace].desks[index].focus = remainder.panes[0].selected
        }
    }

    func move(_ source: UUID, beside target: UUID, axis: SplitAxis, before: Bool = false,
              merge: Bool = false, ratio: Double = 0.5, background: Bool = false, dragging: Bool = false,
              insertion: Int? = nil) -> Bool {
        guard !shutdownPending, !closed, source != target, !dragging || beginDrop(onto: target),
              let from = paneLocation(source), let to = paneLocation(target) else { return false }
        if !dragging {
            guard from.workspace == to.workspace, background || from.workspace == workspaceIndex else { return false }
        }
        let original = state.workspaces[from.workspace].desks[from.tab]
        let destination = state.workspaces[to.workspace].desks[to.tab]
        let local = original.id == destination.id
        // Reordering within a strip only changes the model and selection.
        // Keep the pane, editor and terminal views attached while dragging.
        if local, dragging, merge, var group = original.layout.containing(target),
           let old = group.tabs.firstIndex(where: { $0.id == source }) {
            guard let insertion, group.tabs.indices.contains(insertion), old != insertion,
                  isLoaded(source) else { return false }
            group.tabs.remove(at: old)
            group.tabs.insert(from.pane, at: insertion)
            guard let layout = original.layout.replacing(target, with: .terminal(group)) else { return false }
            state.workspaces[from.workspace].desks[from.tab].layout = layout
            return focusPane(source)
        }
        // Moving the user's active tab offscreen cannot preserve the input target.
        guard !background || local || source != focusedPaneID else { return false }
        // Preserve both drafts on conflict, before loading either desk or moving views.
        if !local, let file = from.pane.file {
            var resolved: String?
            guard matchingFile(file, in: destination, resolved: &resolved) == nil else { return false }
        }
        let remainder = original.layout.replacing(source,with:nil)
        guard let base = local ? remainder : destination.layout, var group = base.containing(target) else { return false }
        let replacement: SplitLayout
        if merge {
            let index = insertion ?? group.tabs.count
            guard (0...group.tabs.count).contains(index) else { return false }
            group.tabs.insert(from.pane, at: index)
            if !background || destination.focus == source { group.selected = source }
            replacement = .terminal(group)
        } else {
            replacement = .splitting(group,adding:from.pane,axis:axis,before:before,share:ratio)
        }
        guard let layout = base.replacing(target,with:replacement),
              (merge && !background) || canUpdateLayout(destination.id,layout:layout) else { return false }
        if background, !local, let remainder, !canUpdateLayout(original.id, layout: remainder) { return false }
        // A move between two dormant desks is pure state. Otherwise both canvases must own live views.
        if !background || canvases[original.id] != nil || canvases[destination.id] != nil {
            for desk in [original,destination] where canvases[desk.id] == nil {
                guard buildCanvas(for:desk) else { return false }
            }
        }
        state.workspaces[to.workspace].desks[to.tab].layout = layout
        if !background {
            state.workspaces[to.workspace].desks[to.tab].focus = source
            state.workspaces[to.workspace].selectedDesk = destination.id
            state.selectedWorkspace = state.workspaces[to.workspace].id
        }
        if !local {
            if from.workspace != to.workspace {
                terminals[source]?.workspaceRoot = state.workspaces[to.workspace].rootDirectory
            }
            if let remainder {
                updateSourceDesk(workspace: from.workspace, index: from.tab, removing: source, remainder: remainder)
            } else {
                removeSourceDesk(workspace: from.workspace, index: from.tab,
                                 successor: from.workspace == to.workspace ? destination.id : nil)
            }
        }
        refreshLayouts([original.id,destination.id],background:background)
        return true
    }

    func windowDidBecomeKey(_ notification: Notification) {
        updateVisibility()
        renderNavigation()
    }
    func windowDidResignKey(_ notification: Notification) {
        (window as? NavigationWindow)?.endHover()
        modifiersChanged([])
        updateVisibility()
        renderNavigation()
    }
    func windowDidChangeOcclusionState(_ notification: Notification) { updateVisibility() }
    func windowDidChangeScreen(_ notification: Notification) {
        updateVisibility()
        if window.isVisible { applyWindowBlur() }
    }
    func windowDidEnterFullScreen(_ notification: Notification) { applyWindowBlur() }
    func windowDidExitFullScreen(_ notification: Notification) { applyWindowBlur() }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !layoutCommitInProgress() else { return false }
        closure.close(self)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        closure.finish()
        didClose?()
    }

    func dispose() {
        closure.finish()
        window.makeFirstResponder(nil)
        presentedTabs.removeAll()
        presentedDesk = nil
        Array(readers.keys).forEach(removeTerminal)
        Array(terminals.keys).forEach(removeTerminal)
        for canvas in canvases.values { canvas.removeFromSuperview() }
        canvases.removeAll()
    }

    private func showTerminalError() {
        let alert = NomooAlert()
        alert.messageText = localized("Unable to start terminal")
        alert.informativeText = localized("Ghostty could not create a terminal surface in this window.")
        alert.beginSheetModal(for: window)
    }
}

extension WorkspaceWindow {
    static var controls: [(String, String, String, Selector)] { [
        ("toggleSidebar", localized("Toggle Sidebar"), "sidebar.left", #selector(toggleNavigation)),
        ("chooseWorkspace", localized("New Workspace"), "square.stack.badge.plus", #selector(addWorkspace)),
        ("splitRight", localized("Split Right"), "rectangle.split.2x1", #selector(addRight)),
        ("splitDown", localized("Split Down"), "rectangle.split.1x2", #selector(addBelow)),
        ("newTab", localized("New Tab"), "plus", #selector(addTab))
    ] }

    @objc private func toggleNavigation() { toggleSidebar() }
    @objc private func addWorkspace() {
        _ = performCommand("chooseWorkspace")
    }
    @objc private func addRight() { split(.sideBySide) }
    @objc private func addBelow() { split(.stacked) }
    @objc private func addTab() {
        newTab()
    }
}


@MainActor
private final class WorkspaceMenuItem: NSMenuItem {
    var handler: (() -> Void)?
    @objc func invoke() { handler?() }
}

@MainActor
private extension NSMenu {
    @discardableResult
    func actionItem(_ title:String, _ symbol:String, _ shortcut:String? = nil, handler:@escaping () -> Void) -> NSMenuItem {
        let item = WorkspaceMenuItem(title:title,action:#selector(WorkspaceMenuItem.invoke),keyEquivalent:"")
        item.target = item
        item.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        item.handler = handler
        if let shortcut { NomooShortcuts.apply(shortcut,to:item) }
        addItem(item)
        return item
    }
}

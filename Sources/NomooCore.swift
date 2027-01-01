import AppKit

/// A short-lived view of the live windows. Never calls prepareTab for queries.
@MainActor
struct NomooCore {
    let windows: [WorkspaceWindow]
    var allowTerminalCLI = true
    let instance = CoreKind.instance.id(TerminalContext.instance)

    struct Failure: LocalizedError {
        var errorDescription: String? { message }
        let code: String
        let message: String
        init(_ code: String, _ message: String) { self.code = code; self.message = message }
    }

    func snapshot() throws -> [CoreObject] {
        var rows = [CoreObject]()
        for window in windows {
            let state = window.state
            let win = CoreKind.window.id(state.id)
            func row(_ type: CoreKind, _ id: UUID) -> CoreObject {
                CoreObject(type: type, id: type.id(id), instanceId: instance, windowId: win)
            }
            var w = row(.window, state.id)
            w.focused = window.window.isKeyWindow
            w.selectedWorkspaceId = CoreKind.workspace.id(state.selectedWorkspace)
            w.focusedTabId = CoreKind.tab.id(window.focusedPaneID)
            w.children = state.workspaces.map { CoreKind.workspace.id($0.id) }
            rows.append(w)
            for workspace in state.workspaces {
                var ws = row(.workspace, workspace.id)
                ws.title = workspace.name
                ws.rootDirectory = workspace.rootDirectory?.path
                ws.metadata = workspace.metadata ?? [:]
                ws.status = workspace.status
                ws.selected = workspace.id == state.selectedWorkspace
                ws.selectedDeskId = CoreKind.desk.id(workspace.selectedDesk)
                ws.children = workspace.desks.map { CoreKind.desk.id($0.id) }
                rows.append(ws)
                for (index, desk) in workspace.desks.enumerated() {
                    var d = row(.desk, desk.id)
                    d.workspaceId = ws.id
                    d.title = window.deskTitle(desk, index: index)
                    d.metadata = desk.metadata ?? [:]
                    d.status = desk.status
                    d.selected = workspace.selectedDesk == desk.id
                    d.focusedTabId = CoreKind.tab.id(desk.focus)
                    d.children = desk.layout.contents.map { CoreKind.tab.id($0.id) }
                    d.layoutRootId = desk.layout.coreID
                    rows.append(d)
                    func visit(_ layout: SplitLayout) {
                        switch layout {
                        case let .pair(id, axis, ratio, a, b):
                            var split = row(.split, id)
                            split.workspaceId = ws.id
                            split.deskId = d.id
                            split.children = [a.coreID, b.coreID]
                            split.axis = axis.rawValue
                            split.ratio = ratio
                            rows.append(split)
                            visit(a)
                            visit(b)
                        case let .terminal(pane):
                            var p = row(.pane, pane.id)
                            p.workspaceId = ws.id
                            p.deskId = d.id
                            p.selectedTabId = CoreKind.tab.id(pane.selected)
                            p.children = pane.tabs.map { CoreKind.tab.id($0.id) }
                            rows.append(p)
                            for tab in pane.tabs {
                                var t = row(.tab, tab.id)
                                t.workspaceId = ws.id
                                t.deskId = d.id
                                t.paneId = p.id
                                t.kind = tab.tool?.rawValue ?? (tab.isTerminal ? "terminal" : "file")
                                t.path = tab.file?.path
                                t.title = window.displayTitle(tab)
                                t.status = tab.status
                                t.metadata = tab.metadata ?? [:]
                                t.selected = tab.id == pane.selected
                                t.visible = t.selected == true && d.selected == true && ws.selected == true
                                t.focused = window.hasInputFocus(tab.id)
                                t.unread = window.isUnread(tab.id)
                                t.loaded = window.isLoaded(tab.id)
                                let terminal = window.terminal(for: tab.id)
                                t.sessionId = terminal?.sessionID.map(CoreKind.session.id)
                                rows.append(t)
                                if let session = terminal?.sessionID {
                                    var s = row(.session, session)
                                    s.workspaceId = ws.id
                                    s.deskId = d.id
                                    s.paneId = p.id
                                    s.tabId = t.id
                                    rows.append(s)
                                }
                            }
                        }
                    }
                    visit(desk.layout)
                }
            }
        }
        var lengths = [String:Int]()
        for group in Dictionary(grouping: rows, by: \.type).values {
            let ids = group.map(\.id).sorted()
            for (a,b) in zip(ids,ids.dropFirst()) {
                guard a != b else { throw Failure("CONFLICT", "Duplicate live identity.") }
                let n = a.commonPrefix(with: b, options: .literal).count + 1
                lengths[a] = max(lengths[a] ?? 0, n)
                lengths[b] = n
            }
        }
        for i in rows.indices {
            let n = max(rows[i].type.prefix.count + 6, lengths[rows[i].id] ?? 0)
            rows[i].shortId = String(rows[i].id.prefix(n))
        }
        return rows
    }

    func owner(of item: CoreObject) -> WorkspaceWindow? {
        windows.first { CoreKind.window.id($0.state.id) == item.windowId }
    }

    func availableOwner(of item: CoreObject) throws -> WorkspaceWindow {
        guard let window = owner(of: item) else { throw missing }
        guard window.acceptsAutomation else { throw Failure("BUSY", "Finish the pending operation or dialog first.") }
        return window
    }

    @discardableResult
    func focusTab(_ id: UUID) -> Bool {
        guard let window = windows.first(where: { $0.acceptsAutomation && $0.prepareTab(id) }) else { return false }
        return window.focusPane(id)
    }

    func perform(_ q: CoreRequest) -> AutomationReply {
        var reply = AutomationReply(success: true)
        reply.instance = instance
        do {
            try q.validate()
            if q.action == "capabilities" {
                reply.actions = CommandCatalog.actions.filter { allowTerminalCLI || !$0.hasPrefix("terminal.") }
            } else {
                reply.objects = try execute(q)
            }
        } catch {
            reply.success = false
            reply.objects = nil
            reply.code = (error as? Failure)?.code ?? "INVALID_ARGUMENT"
            reply.message = (error as? Failure)?.message ?? error.localizedDescription
        }
        return reply
    }

    private var missing: Failure { Failure("TARGET_GONE", "Object or originating session is no longer available.") }

    // Resolve against one snapshot for the whole command. Do not enumerate
    // working directories or construct transport replies for internal lookups.
    func resolve(_ value: String, _ kind: CoreKind?, for q: CoreRequest, in rows: [CoreObject]) throws -> CoreObject {
        if value == "self" || value == "focused" {
            let tab: CoreObject
            if value == "self" {
                guard let source = q.source else { throw Failure("NO_CONTEXT", "Specify a target or run inside Nomoo.") }
                guard let id = CoreKind.tab.decode(source),
                      let origin = rows.first(where: { $0.id == CoreKind.tab.id(id) }),
                      q.instance == nil || q.instance == instance,
                      q.session == nil || q.session == origin.sessionId else { throw missing }
                tab = origin
            } else {
                guard !["new", "set", "file.open"].contains(q.action), let current = rows.first(where: { $0.type == .tab && $0.focused == true })
                else { throw missing }
                tab = current
            }
            guard let id = tab.reference(kind ?? .tab), let result = rows.first(where: { $0.id == id })
            else { throw missing }
            return result
        }
        let uuid = UUID(uuidString: value)
        let matches = rows.filter { row in
            guard kind == nil || kind == row.type else { return false }
            if let uuid { return row.id == row.type.id(uuid) }
            if row.id == value { return true }
            return ["get","focus"].contains(q.action) && value.count >= row.type.prefix.count + 6 &&
                row.id.hasPrefix(value)
        }
        guard let result = matches.first else { throw missing }
        guard matches.count == 1 else { throw Failure("AMBIGUOUS", "Use the complete typed ID.") }
        return result
    }

    func withDirectory(_ item: CoreObject) -> CoreObject {
        guard let tab = item.reference(.tab).flatMap(CoreKind.tab.decode),
              let terminal = owner(of: item)?.terminal(for: tab) else { return item }
        var result = item
        result.cwd = terminal.workingDirectory?.path
        return result
    }

    private func execute(_ q: CoreRequest) throws -> [CoreObject] {
        let rows = try snapshot()
        func resolve(_ value: String, _ kind: CoreKind?) throws -> CoreObject {
            try self.resolve(value, kind, for: q, in: rows)
        }
        if q.action == "file.open", let file = q.file {
            let source = try resolve(q.reference ?? "self", .tab)
            let window = try availableOwner(of: source)
            guard let target = CoreKind.tab.decode(source.id) else { throw missing }
            guard let reference = FileReference.destination(file, relativeTo: URL(fileURLWithPath: "/")),
                  reference.url.isFileURL, (try? reference.url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { throw Failure("INVALID_ARGUMENT", "File not found.") }
            guard window.prepareTab(target),
                  let opened = window.newTab(file: reference.url, line: reference.line, backgroundSource: target)
            else { throw Failure("CONFLICT", "Background open requires a hidden Desk. Use file open for foreground navigation.") }
            return try snapshot().filter { $0.id == CoreKind.tab.id(opened) }
        }
        if q.action == "new", let kind = q.kind, let path = q.cwd {
            let cwd = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            let parent = try resolve(q.scopes.values.first ?? "self", q.scopes.keys.first ?? CoreRequest.parents(for: kind).first)
            let window = try availableOwner(of: parent)
            let root = q.rootDirectory.map { URL(fileURLWithPath:$0, isDirectory:true) }
            guard WorkspaceState.usableDirectory(cwd), root.map(WorkspaceState.usableDirectory) ?? true else {
                throw Failure("INVALID_ARGUMENT", "Directory does not exist or is inaccessible.")
            }
            let created: UUID?
            switch kind {
            case .workspace:
                created = window.newWorkspace(directory: q.defaultCWD == true ? root ?? cwd : cwd, name: q.title, background: true, root:root)?.desks.first?.focus
            case .desk:
                guard let id = CoreKind.workspace.decode(parent.id) else { throw missing }
                created = window.newDesk(in: id, directory: q.defaultCWD == true ? nil : cwd, fallback:cwd, title: q.title, background: true)
            case .tab:
                guard let id = CoreKind.tab.decode(parent.focusedTabId ?? parent.selectedTabId ?? parent.id) else { throw missing }
                created = window.appendTerminal(beside: id, directory: cwd, title: q.title)
            default: throw Failure("INVALID_ARGUMENT", "Cannot create this type.")
            }
            guard let created else { throw Failure("CONFLICT", "Cannot start terminal.") }
            let after = try snapshot()
            guard let tab = after.first(where: { $0.id == CoreKind.tab.id(created) }) else { throw missing }
            return after.filter { $0.id == tab.reference($0.type) && CoreRequest.editable.contains($0.type) }
        }
        if q.action == "tree" || q.action == "list" {
            var scopes = [CoreKind:String]()
            for kind in [CoreKind.window, .workspace, .desk, .pane, .tab] {
                guard let ref = q.scopes[kind] else { continue }
                let object = try resolve(ref, kind)
                guard scopes.allSatisfy({ object.reference($0.key) == $0.value }) else {
                    throw Failure("CONFLICT", "The specified filters refer to different branches of the workspace.")
                }
                scopes[kind] = object.id
            }
            if q.action == "list", q.kind == nil, scopes.isEmpty {
                scopes[.workspace] = try resolve("self", .workspace).id
            }
            return rows.filter { row in
                (q.action == "tree" || row.type == (q.kind ?? .tab)) &&
                    scopes.allSatisfy { row.reference($0.key) == $0.value }
            }
        }
        let item = try resolve(q.reference ?? "self", q.kind)
        if q.action == "here" {
            var result = withDirectory(item)
            result.tabId = item.id
            return [result]
        }
        if q.action == "get", q.includeRootInputs == true, item.type == .workspace,
           let window = owner(of:item), let id = item.type.decode(item.id),
           let workspace = window.state.workspaces.first(where: { $0.id == id }) {
            var result = item
            let inputs = window.rootInputs(workspace)
            result.terminalDirectories = inputs.terminals
            result.fileDirectories = inputs.files
            return [result]
        }
        guard ["set","focus"].contains(q.action) else { return [withDirectory(item)] }
        let window = try availableOwner(of: item)
        guard let id = item.type.decode(item.id) else { throw missing }
        let success: Bool
        if q.action == "set" {
            let metadata = try q.applying(to: item.metadata ?? [:])
            let root = q.rootDirectory.map { URL(fileURLWithPath:$0, isDirectory:true) }
            guard root.map(WorkspaceState.usableDirectory) ?? true else {
                throw Failure("INVALID_ARGUMENT", "Root directory does not exist or is inaccessible.")
            }
            let title = q.autoTitle == true ? "" : q.title
            success = window.updateItem(id, title:title, status:q.status, metadata:metadata,
                                        root:root, clearRoot:q.clearRoot == true)
        } else {
            success = try focus(item, in: rows)
        }
        guard success else { throw Failure("CONFLICT", "The window could not complete this action.") }
        guard let updated = try snapshot().first(where: { $0.id == item.id }) else { throw missing }
        return [updated]
    }

    func focus(_ item: CoreObject, in rows: [CoreObject]) throws -> Bool {
        let target: String?
        switch item.type {
        case .workspace: target = rows.first(where: { $0.id == item.selectedDeskId })?.focusedTabId
        case .window, .desk: target = item.focusedTabId
        case .pane: target = item.selectedTabId
        case .tab: target = item.id
        case .session: target = item.tabId
        default: throw Failure("UNSUPPORTED", "This object cannot receive focus.")
        }
        guard let target, let tab = CoreKind.tab.decode(target) else { throw missing }
        return focusTab(tab)
    }
}

extension WorkspaceWindow {
    var acceptsAutomation: Bool {
        !shutdownPending && NSApp.modalWindow == nil && window.attachedSheet == nil
    }
}

private extension SplitLayout {
    var coreID: String {
        switch self {
        case .terminal(let pane): return CoreKind.pane.id(pane.id)
        case .pair(let id, _, _, _, _): return CoreKind.split.id(id)
        }
    }
}

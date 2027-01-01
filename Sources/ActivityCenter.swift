import AppKit
import UserNotifications

@MainActor
final class ActivityCenter {
    var windows: () -> [WorkspaceWindow] = { [] }
    var preferences: () -> NoticePreferences = { NoticePreferences() }
    var testMode = false
    // A floating panel and several visible panes can observe the same store.
    let views = NSHashTable<ActivityView>.weakObjects()
    private func refreshViews() {
        for view in views.allObjects { view.refresh() }
    }
    private var lastChange = 0
    private var statusOrder: [UUID: Int] = [:]

    struct StatusItem {
        let type: CoreKind
        let id: String
        let title: String
        let parentPath: String
        var path: String { parentPath.isEmpty ? title : parentPath + "  /  " + title }
        let status: String
        let tabKind: String?
        let order: Int
    }

    func statusChanged(_ id: UUID) {
        lastChange += 1
        statusOrder[id] = lastChange
        // Discard retired IDs periodically without rebuilding a CLI tree for every update.
        if lastChange.isMultiple(of: 128) { _ = statuses() }
    }

    /// Only materialize entities with explicit status. Split, session, focus and
    /// short-ID resolution are not needed for rendering or filtering this list.
    func statuses() -> [StatusItem] {
        var result: [StatusItem] = []
        var live = Set<UUID>()
        func append(_ type: CoreKind, _ id: UUID, _ status: String, _ title: String, _ parent: String, kind: String? = nil) {
            live.insert(id)
            result.append(StatusItem(type: type, id: type.id(id), title: title, parentPath: parent,
                                     status: status, tabKind: kind, order: statusOrder[id, default: 0]))
        }
        for window in windows() {
            for workspace in window.state.workspaces {
                if let status = workspace.status, !status.isEmpty {
                    append(.workspace, workspace.id, status, workspace.name, "")
                }
                for (index, desk) in workspace.desks.enumerated() {
                    let name = window.deskTitle(desk, index: index)
                    if let status = desk.status, !status.isEmpty {
                        append(.desk, desk.id, status, name, workspace.name)
                    }
                    desk.layout.forEachPane { pane in
                        for tab in pane.tabs {
                            guard let status = tab.status, !status.isEmpty else { continue }
                            let title = window.displayTitle(tab)
                            append(.tab, tab.id, status, title, workspace.name + "  /  " + name, kind: tab.kind)
                        }
                    }
                }
            }
        }
        statusOrder = statusOrder.filter { live.contains($0.key) }
        return result
    }

    private(set) var records: [Notice] = []
    private var requests: [(String, String)] = []
    private var deliveries: [(String, Date)] = []
    private var jumping = false
    private var core: NomooCore { NomooCore(windows: windows()) }

    func objects() -> [CoreObject] { (try? core.snapshot()) ?? [] }

    func source(_ tab: CoreObject, in rows: [CoreObject]) -> String {
        source(tab) { id in rows.first { $0.id == id }?.title }
    }

    func source(_ tab: CoreObject, title: (String) -> String?) -> String {
        [tab.workspaceId, tab.deskId, tab.id].compactMap { $0.flatMap(title) }.joined(separator: "  /  ")
    }

    // Resize and title updates can arrive in bursts. Commands flush pending updates synchronously.
    private var refreshPending = false
    func scheduleRefresh() {
        guard !refreshPending, !records.isEmpty || views.count > 0 else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.08) { [weak self] in
            if let self, self.refreshPending { self.refresh() }
        }
    }

    func refresh() {
        refreshPending = false
        if records.isEmpty && views.count == 0 { return }
        if !records.isEmpty { refreshSources() }
        publish()
    }

    // Refresh only the tabs with live notices. A full CLI snapshot also builds
    // split/session objects and resolves short IDs for every unrelated desk.
    private func refreshSources() {
        var pending: [UUID: [Int]] = [:]
        for i in records.indices where records[i].targetState == "live" {
            guard let id = CoreKind.tab.decode(records[i].tabId) else {
                records[i].targetState = "closed"
                continue
            }
            pending[id, default: []].append(i)
        }
        guard !pending.isEmpty else { return }
        for window in windows() {
            for workspace in window.state.workspaces {
                for (index, desk) in workspace.desks.enumerated() {
                    desk.layout.forEachPane { pane in
                        for tab in pane.tabs {
                            guard let indices = pending.removeValue(forKey: tab.id) else { continue }
                            let session = window.terminal(for: tab.id)?.sessionID.map(CoreKind.session.id)
                            let title = window.deskTitle(desk, index: index)
                            let path = [workspace.name, title, window.displayTitle(tab)].joined(separator: "  /  ")
                            for i in indices {
                                if let original = records[i].sessionId, original != session {
                                    records[i].targetState = "sessionChanged"
                                    continue
                                }
                                records[i].source = path
                                records[i].workspaceId = CoreKind.workspace.id(workspace.id)
                                records[i].deskId = CoreKind.desk.id(desk.id)
                            }
                        }
                    }
                    if pending.isEmpty { return }
                }
            }
        }
        for indices in pending.values {
            for i in indices { records[i].targetState = "closed" }
        }
    }

    private func publish() {
        let pending = records.filter(\.unread)
        let ids = Set(pending.compactMap { CoreKind.tab.decode($0.tabId) })
        for window in windows() { window.syncActivity(ids, count: pending.count) }
        refreshViews()
    }

    func userEntered(_ id: UUID) {
        guard !jumping else { return }
        let tab = CoreKind.tab.id(id)
        read(Set(records.filter { $0.tabId == tab && $0.unread }.map(\.id)))
    }

    func read(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for i in records.indices where ids.contains(records[i].id) && records[i].readAt == nil {
            records[i].readAt = Date()
        }
        publish()
    }

    func clear(_ ids: Set<String>) {
        records.removeAll { ids.contains($0.id) }
        if !testMode && !ids.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: Array(ids)) }
        publish()
    }

    func jump(_ id: String? = nil) -> Bool {
        guard let item = records.first(where: { id == nil ? $0.unread : $0.id == id }) else { return false }
        return jump(to: item) == .success
    }

    private enum JumpResult { case success, busy, gone, conflict }

    private func jump(to item: Notice) -> JumpResult {
        guard item.targetState == "live", let tab = CoreKind.tab.decode(item.tabId),
              let owner = windows().first(where: { $0.containsPane(tab) }),
              item.sessionId == nil || item.sessionId == owner.terminal(for:tab)?.sessionID.map(CoreKind.session.id)
        else { return .gone }
        guard !jumping, owner.acceptsAutomation else { return .busy }
        let before = records.filter { $0.tabId == item.tabId && $0.unread }
        jumping = true
        defer { jumping = false }
        guard core.focusTab(tab) else { return .conflict }
        read(Set(before.map(\.id)))
        return .success
    }

    func perform(_ q: NoticeRequest) -> AutomationReply {
        if refreshPending { refresh() }
        func failure(_ code: String, _ message: String) -> AutomationReply {
            var reply = AutomationReply(success: false, message: message)
            reply.code = code
            return reply
        }
        let gone = failure("TARGET_GONE","Notification or source is no longer available.")
        var result = NoticeResult()
        let tabRef = q.tab ?? (q.action == "notify" ? "self" : nil)
        let rows: [CoreObject]
        let tab: CoreObject?, workspace: CoreObject?
        do {
            rows = tabRef == nil && q.workspace == nil ? [] : try core.snapshot()
            var query = CoreRequest("get")
            query.source = q.source
            query.session = q.session
            query.instance = q.instance
            func resolve(_ ref: String, _ kind: CoreKind) throws -> CoreObject {
                guard ref == "self" || kind.decode(ref) != nil else {
                    throw NomooCore.Failure("TARGET_GONE","Invalid notification target.")
                }
                return try core.resolve(ref, kind, for: query, in: rows)
            }
            tab = try tabRef.map { try resolve($0, .tab) }
            workspace = try q.workspace.map { try resolve($0, .workspace) }
        } catch let error as NomooCore.Failure {
            return failure(error.code, error.message)
        } catch {
            return failure("INVALID_ARGUMENT", error.localizedDescription)
        }
        if let tab, let workspace, tab.workspaceId != workspace.id {
            return failure("CONFLICT", "The tab does not belong to the specified workspace.")
        }
        let matches = records.filter {
            (q.id == nil || $0.id == q.id) && (tab == nil || $0.tabId == tab?.id) &&
            (workspace == nil || $0.workspaceId == workspace?.id) && (q.kind == nil || $0.kind == q.kind)
        }
        if q.id != nil && matches.isEmpty { return gone }
        let unread = matches.filter(\.unread)
        result.unreadNotificationCount = unread.count
        result.unreadTabCount = Set(unread.map(\.tabId)).count
        switch q.action {
        case "notify":
            guard let tab, tab.loaded == true, let title = q.title, let kind = q.kind,
                  let workspace = tab.workspaceId, let desk = tab.deskId else { return gone }
            if let key = q.requestId, let prior = requests.first(where: { $0.0 == key }) {
                guard let item = records.first(where: { $0.id == prior.1 }) else { return gone }
                guard item.tabId == tab.id, item.kind == kind, item.title == title, item.body == q.body else {
                    return failure("CONFLICT","Request ID already used for another notification.")
                }
                guard item.targetState == "live", item.sessionId == tab.sessionId else { return gone }
                result.items = [item]
            } else {
                let now = Date()
                let item: Notice
                if !jumping, let index = records.firstIndex(where: {
                    $0.unread && $0.tabId == tab.id && $0.sessionId == tab.sessionId &&
                    $0.kind == kind && $0.title == title && $0.body == q.body && now.timeIntervalSince($0.updatedAt) < 10
                }) {
                    var merged = records.remove(at: index)
                    merged.updatedAt = now
                    merged.repeatCount += 1
                    item = merged
                } else {
                    var entry = Notice(id:"ntf_" + CoreKind.encode(UUID()),
                        tabId:tab.id, sessionId:tab.sessionId, workspaceId:workspace, deskId:desk,
                        source:source(tab,in:rows),kind:kind,title:title,body:q.body,createdAt:now,updatedAt:now)
                    let prefs = preferences()
                    deliveries.removeAll { now.timeIntervalSince($0.1) >= 60 }
                    if !testMode && prefs.banners && !q.silent && !(prefs.suppressFocused && NSApp.isActive && tab.focused == true)
                        && deliveries.count < 20 && !deliveries.contains(where: { $0.0 == tab.id && now.timeIntervalSince($0.1) < 5 }) {
                        deliveries.append((tab.id,now))
                        entry.systemDelivery = "pending"
                        submit(entry, prefs)
                    }
                    item = entry
                }
                if let key = q.requestId {
                    requests.append((key,item.id))
                    if requests.count > 400 { requests.removeFirst() }
                }
                if records.count >= 200 { records.remove(at: records.lastIndex { !$0.unread } ?? records.count - 1) }
                records.insert(item,at:0)
                result.items = [item]
                publish()
            }
        case "list":
            let filtered = q.unread ? unread : matches
            result.total = filtered.count
            result.items = Array(filtered.dropFirst(q.offset).prefix(q.limit))
        case "unread": break
        case "get": result.items = matches
        case "read":
            let ids = Set(matches.filter { $0.readAt == nil }.map(\.id))
            result.affected = ids.count
            read(ids)
        case "clear":
            let ids = Set(matches.filter { !q.read || $0.readAt != nil }.map(\.id))
            result.affected = ids.count
            clear(ids)
        case "focus":
            guard let selected = q.next ? unread.first : matches.first else { return failure("NO_UNREAD","No unread notifications.") }
            switch jump(to: selected) {
            case .success: result.items = records.filter { $0.id == selected.id }
            case .gone: return gone
            case .busy: return failure("BUSY","The target window is busy.")
            case .conflict: return failure("CONFLICT","Could not focus the original Tab.")
            }
        default: return failure("INVALID_ARGUMENT","Unknown notification command.")
        }
        var reply = AutomationReply(success:true)
        reply.notices = result
        if let size = try? JSONEncoder().encode(reply).count, size > AutomationSocket.replyLimit {
            return failure("TOO_LARGE","Use a smaller --limit.")
        }
        return reply
    }

    // Authorization may finish long after the user changed settings. Apply
    // the stricter of the original and current choices before submitting.
    static func bannerContent(for entry: Notice, requested: NoticePreferences,
                              current: NoticePreferences, focused: Bool) -> UNNotificationContent? {
        guard entry.unread, requested.banners, current.banners,
              !(focused && (requested.suppressFocused || current.suppressFocused)) else { return nil }
        let content = UNMutableNotificationContent()
        let hideTitle = requested.privateTitles || current.privateTitles
        content.title = hideTitle ? localized("New activity in Nomoo") : entry.title
        if !hideTitle { content.subtitle = localized(entry.kind.capitalized) }
        if requested.sound && current.sound { content.sound = .default }
        return content
    }

    private func submit(_ entry: Notice, _ prefs: NoticePreferences) {
        Task { [weak self] in
            let center = UNUserNotificationCenter.current()
            var state = "denied"
            do {
                let permission = await center.notificationSettings().authorizationStatus
                let allowed: Bool
                switch permission {
                case .notDetermined: allowed = try await center.requestAuthorization(options:[.alert,.sound])
                case .authorized, .provisional: allowed = true
                default: allowed = false
                }
                if allowed {
                    guard let self, let live = records.first(where: { $0.id == entry.id }) else { return }
                    let focused = NSApp.isActive && CoreKind.tab.decode(live.tabId).map { id in
                        self.windows().contains { $0.hasInputFocus(id) }
                    } == true
                    if let content = Self.bannerContent(for: live, requested: prefs,
                                                        current: preferences(), focused: focused) {
                        try await center.add(UNNotificationRequest(identifier:entry.id, content:content, trigger:nil))
                        state = "submitted"
                    } else {
                        state = "suppressed"
                    }
                }
            } catch { state = "failed" }
            guard let self, let i = self.records.firstIndex(where: { $0.id == entry.id }) else { return }
            self.records[i].systemDelivery = state
            self.refreshViews()
        }
    }
}

import Foundation

struct ReadingPosition: Codable, Sendable {
    var source: Bool
    var offset: Int
    var scrollY: Double
}

enum ToolKind: String, Codable, Sendable {
    case files, activity

    var label: String { localized(self == .files ? "Files" : "Activity") }
}

struct ContentTab: Codable, Sendable {
    var historyID: UUID?
    var position: ReadingPosition?
    var id = UUID()
    var directory: URL
    var file: URL?
    var tool: ToolKind?
    var isTerminal: Bool { file == nil && tool == nil }
    var line: Int?
    var title: String?
    var status: String?
    var metadata: [String: String]?
    var isMarkdown: Bool { ["md", "markdown", "mdown"].contains(file?.pathExtension.lowercased() ?? "") }
    var kind: String {
        if let tool { return tool.rawValue }
        guard file != nil else { return "terminal" }
        return line == nil && isMarkdown ? "markdown" : "file"
    }
    var label: String { title ?? tool?.label ?? file?.lastPathComponent ?? localized("Terminal") }
}

struct PaneState: Codable, Sendable {
    var id = UUID()
    var tabs: [ContentTab]
    var selected: UUID

    init(_ tab: ContentTab) {
        tabs = [tab]
        selected = tab.id
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if values.contains(.tabs) {
            id = try values.decode(UUID.self, forKey: .id)
            tabs = try values.decode([ContentTab].self, forKey: .tabs)
            selected = try values.decode(UUID.self, forKey: .selected)
            guard tabs.contains(where: { $0.id == selected }) else { throw CocoaError(.fileReadCorruptFile) }
        } else {
            // A legacy leaf stored the session directly.
            let legacy = try ContentTab(from: decoder)
            tabs = [legacy]
            selected = legacy.id
        }
    }
}

enum SplitAxis: String, Codable, Sendable {
    case sideBySide, stacked
}

indirect enum SplitLayout: Codable, Sendable {
    case terminal(PaneState)
    case pair(UUID, SplitAxis, Double, SplitLayout, SplitLayout)

    // Traverse leaves in display order without building an array at every split.
    func forEachPane(_ visit: (PaneState) -> Void) {
        switch self {
        case .terminal(let pane): visit(pane)
        case .pair(_, _, _, let first, let second):
            first.forEachPane(visit)
            second.forEachPane(visit)
        }
    }

    var contents: [ContentTab] {
        var result = [ContentTab]()
        forEachPane { result.append(contentsOf: $0.tabs) }
        return result
    }

    func tab(_ id: UUID) -> ContentTab? {
        switch self {
        case .terminal(let pane): return pane.tabs.first { $0.id == id }
        case .pair(_, _, _, let first, let second): return first.tab(id) ?? second.tab(id)
        }
    }

    func containing(_ tabID: UUID) -> PaneState? {
        switch self {
        case .terminal(let pane): return pane.tabs.contains { $0.id == tabID } ? pane : nil
        case .pair(_, _, _, let first, let second): return first.containing(tabID) ?? second.containing(tabID)
        }
    }

    var panes: [PaneState] {
        var result = [PaneState]()
        forEachPane { result.append($0) }
        return result
    }

    func replacing(_ paneID: UUID, with replacement: SplitLayout?) -> SplitLayout? {
        switch self {
        case .terminal(var pane):
            guard let index = pane.tabs.firstIndex(where: { $0.id == paneID }) else { return self }
            if let replacement { return replacement }
            pane.tabs.remove(at: index)
            guard !pane.tabs.isEmpty else { return nil }
            if pane.selected == paneID { pane.selected = pane.tabs[min(index, pane.tabs.count - 1)].id }
            return .terminal(pane)
        case .pair(let id, let axis, let ratio, let first, let second):
            let leading = first.replacing(paneID, with: replacement)
            let trailing = second.replacing(paneID, with: replacement)
            if let leading, let trailing { return .pair(id, axis, ratio, leading, trailing) }
            return leading ?? trailing
        }
    }

    // Removing an entire pane must never select or load one of its other
    // doomed tabs. A single-tab close still prefers its next neighbour.
    func removingTabs(_ ids: Set<UUID>) -> SplitLayout? {
        switch self {
        case .terminal(var pane):
            guard let first = pane.tabs.firstIndex(where: { ids.contains($0.id) }) else { return self }
            pane.tabs.removeAll { ids.contains($0.id) }
            guard !pane.tabs.isEmpty else { return nil }
            if ids.contains(pane.selected) { pane.selected = pane.tabs[min(first, pane.tabs.count - 1)].id }
            return .terminal(pane)
        case .pair(let id, let axis, let ratio, let first, let second):
            let left = first.removingTabs(ids)
            let right = second.removingTabs(ids)
            if let left, let right { return .pair(id, axis, ratio, left, right) }
            return left ?? right
        }
    }

    func updatingRatio(_ splitID: UUID, to newRatio: Double) -> SplitLayout {
        guard case .pair(let id, let axis, let ratio, let first, let second) = self else { return self }
        if splitID == id { return .pair(id, axis, newRatio, first, second) }
        return .pair(id, axis, ratio, first.updatingRatio(splitID, to: newRatio),
                     second.updatingRatio(splitID, to: newRatio))
    }

    static func splitting(_ pane: PaneState, adding tab: ContentTab, axis: SplitAxis,
                          before: Bool, share: Double) -> SplitLayout {
        let original = SplitLayout.terminal(pane)
        let added = SplitLayout.terminal(PaneState(tab))
        return .pair(UUID(),axis,before ? share : max(0.1,1 - share),
                     before ? added : original, before ? original : added)
    }

    // A pane's share is always relative to its immediate sibling.
    func resizing(_ paneID: UUID, share: Double) -> SplitLayout? {
        guard case let .pair(id,axis,ratio,first,second) = self else { return nil }
        if case let .terminal(pane) = first, pane.id == paneID {
            return .pair(id,axis,share,first,second)
        }
        if case let .terminal(pane) = second, pane.id == paneID {
            return .pair(id,axis,max(0.1,1 - share),first,second)
        }
        if let child = first.resizing(paneID,share:share) { return .pair(id,axis,ratio,child,second) }
        if let child = second.resizing(paneID,share:share) { return .pair(id,axis,ratio,first,child) }
        return nil
    }

    func combining(_ from: PaneState, with to: PaneState, merge: Bool, focus: UUID) -> SplitLayout {
        func visit(_ node: SplitLayout) -> SplitLayout? {
            switch node {
            case .terminal(var pane):
                if pane.id == from.id { return merge ? nil : .terminal(to) }
                if pane.id != to.id { return node }
                if !merge { return .terminal(from) }
                pane.tabs.append(contentsOf:from.tabs)
                if from.selected == focus { pane.selected = focus }
                return .terminal(pane)
            case .pair(let id,let axis,let ratio,let a,let b):
                let left = visit(a), right = visit(b)
                guard let left, let right else { return left ?? right }
                return .pair(id,axis,ratio,left,right)
            }
        }
        return visit(self) ?? self
    }

    func mappingTabs(_ update: (ContentTab) -> ContentTab) -> SplitLayout {
        switch self {
        case .terminal(var pane):
            pane.tabs = pane.tabs.map(update)
            return .terminal(pane)
        case .pair(let id, let axis, let ratio, let first, let second):
            return .pair(id, axis, ratio, first.mappingTabs(update), second.mappingTabs(update))
        }
    }
}

struct DeskState: Codable, Sendable {
    var id = UUID()
    var title: String?
    var status: String?
    var metadata: [String: String]?
    var layout: SplitLayout
    var focus: UUID
    // nil follows the automatic rule. true is a manual fold. false keeps a
    // manually opened Desk open while it has just one always-visible tab.
    var sidebarCollapsed: Bool?
    var showsRegularTabs: Bool?

    init(pane: ContentTab) {
        layout = .terminal(PaneState(pane))
        focus = pane.id
    }
}

// Classify before applying disclosure. The focused tab is always included,
// even in a background Desk. A tab with both status and unread counts once.
struct DeskSidebar {
    private(set) var listed: [ContentTab] = []
    private(set) var regularCount = 0
    private(set) var unreadCount = 0
    private(set) var inlineTab: ContentTab?
    private(set) var collapsed = false
    private(set) var showsRegular = false
    private(set) var autoCollapseApplies = false

    init(_ desk: DeskState, unread: Set<UUID>, autoCollapse: Bool, inlineSingle: Bool) {
        var alwaysCount = 0
        var first: ContentTab?
        desk.layout.forEachPane { pane in
            for tab in pane.tabs {
                let hasUnread = unread.contains(tab.id)
                if hasUnread { unreadCount += 1 }
                if tab.id == desk.focus || hasUnread || !(tab.status ?? "").isEmpty {
                    alwaysCount += 1
                    if alwaysCount == 1 { first = tab }
                } else {
                    regularCount += 1
                    if desk.showsRegularTabs != true { continue }
                }
                if desk.sidebarCollapsed != true { listed.append(tab) }
            }
        }

        autoCollapseApplies = autoCollapse && alwaysCount == 1
        let finishedShowingRegular = desk.showsRegularTabs == true && regularCount == 0
        collapsed = desk.sidebarCollapsed == true ||
            (autoCollapseApplies && (desk.sidebarCollapsed == nil || finishedShowingRegular))
        showsRegular = !collapsed && regularCount > 0 && desk.showsRegularTabs == true
        if collapsed {
            if inlineSingle && alwaysCount == 1 { inlineTab = first }
            listed.removeAll()
        }
    }
}

struct WorkspaceState: Codable, Sendable {
    var terminalHistoryIDs: Set<UUID> {
        Set(desks.flatMap { $0.layout.contents }.compactMap { tab in
            tab.isTerminal ? (tab.historyID ?? tab.id) : nil
        })
    }

    // Keep existing workspace files readable across the terminology change.
    private enum CodingKeys: String, CodingKey {
        case id, name, automaticName, status, metadata, rootDirectory
        case desks = "tabs"
        case selectedDesk = "selectedTab"
    }

    var id = UUID()
    var name: String
    var automaticName: Bool?
    var manualTitle: String? { automaticName == true ? nil : name }
    var status: String?
    var metadata: [String: String]?
    var rootDirectory: URL?

    // Old snapshots lack a naming mode. Only migrate exact default placeholders.
    mutating func migrateLegacyTitles(at index: Int) {
        guard automaticName == nil else { return }
        automaticName = ["Workspace", "工作区", "Workspace \(index + 1)", "工作区 \(index + 1)"].contains(name)
        for i in desks.indices {
            if let title = desks[i].title, ["Desk \(i + 1)", "工作台 \(i + 1)"].contains(title) {
                desks[i].title = nil
            }
        }
    }

    static func usableDirectory(_ url: URL) -> Bool {
        guard url.isLocalFileLocation else { return false }
        var folder: ObjCBool = false
        let fm = FileManager.default
        return fm.fileExists(atPath:url.path, isDirectory:&folder) && folder.boolValue &&
            fm.isReadableFile(atPath:url.path) && fm.isExecutableFile(atPath:url.path)
    }

    var availableRoot: URL? {
        rootDirectory.flatMap { Self.usableDirectory($0) ? $0 : nil }
    }

    // Legacy focused directory, independent of the workspace root.
    var directory: URL {
        let group = desks.first { $0.id == selectedDesk }
        return group?.layout.contents.first { $0.id == group?.focus }?.directory ?? FileManager.default.homeDirectoryForCurrentUser
    }
    var desks: [DeskState]
    var selectedDesk: UUID

    init(directory: URL, name: String? = nil) {
        self.name = name ?? localized("Workspace")
        automaticName = name == nil
        let entry = DeskState(pane: ContentTab(directory: directory))
        desks = [entry]
        selectedDesk = entry.id
    }
}

struct WindowState: Codable, Sendable {
    var id = UUID()
    var workspaces: [WorkspaceState]
    var selectedWorkspace: UUID
    var sidebarVisible = true
    var sidebarWidth: CGFloat?
    var windowFrame: CGRect?
    var collapsedWorkspaces: Set<UUID>?

    init(workspace: WorkspaceState) {
        workspaces = [workspace]
        selectedWorkspace = workspace.id
    }

    // The disk snapshot and the live window must pick the same successor, including
    // the IDs of the replacement workspace when archiving the last one.
    mutating func removeWorkspace(at index: Int) -> WorkspaceState {
        let removed = workspaces.remove(at: index)
        if workspaces.isEmpty {
            workspaces.append(WorkspaceState(directory: FileManager.default.homeDirectoryForCurrentUser))
        }
        if selectedWorkspace == removed.id {
            selectedWorkspace = workspaces[min(index, workspaces.count - 1)].id
        }
        collapsedWorkspaces?.remove(removed.id)
        return removed
    }

    func startingNewSessions() -> WindowState {
        var result = self
        for workspace in result.workspaces.indices {
            for desk in result.workspaces[workspace].desks.indices {
                var entry = result.workspaces[workspace].desks[desk]
                let layout = entry.layout
                entry.layout = layout.renewingTabIDs { old, new in
                    if entry.focus == old { entry.focus = new }
                }
                result.workspaces[workspace].desks[desk] = entry
            }
        }
        return result
    }
}

private extension SplitLayout {
    func renewingTabIDs(_ renewed: (UUID, UUID) -> Void) -> SplitLayout {
        switch self {
        case .terminal(let pane):
            var next = pane
            for i in next.tabs.indices {
                let old = next.tabs[i].id
                if next.tabs[i].isTerminal && next.tabs[i].historyID == nil { next.tabs[i].historyID = old }
                next.tabs[i].id = UUID()
                if next.selected == old { next.selected = next.tabs[i].id }
                renewed(old, next.tabs[i].id)
            }
            return .terminal(next)
        case .pair(let id, let axis, let ratio, let first, let second):
            return .pair(id, axis, ratio, first.renewingTabIDs(renewed), second.renewingTabIDs(renewed))
        }
    }
}

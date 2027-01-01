import Foundation

public enum AutomationAction: String, Codable, Sendable {
    case core, activity, terminal, keybinding, layout, control
    case workspaceNew = "workspace.new"
    case workspaceList = "workspace.list"
    case paneSplit = "pane.split"
    case deskNew = "desk.new"
    case deskFocus = "desk.focus"
    case groupNew = "group.new"
    case groupFocus = "group.focus"
    case layoutNew = "layout.new"
    case tabMerge = "tab.merge"
    case tabNew = "tab.new"
    case itemSet = "item.set"
    case tabMove = "tab.move"
    case notify
    case openPath = "path.open"
    case fileOpen = "file.open"
}

public enum AutomationDirection: String, Codable, Sendable {
    case right, down
}

public enum AutomationStatus: String, Codable, Sendable {
    case done, failed
}

public struct AutomationRequest: Codable, Sendable {
    public var activity: NoticeRequest?
    public var terminal: TerminalRequest?
    public var layout: LayoutRequest?
    public var keybinding: KeybindingRequest?
    public var control: ControlRequest?
    public var core: CoreRequest?
    public var version = 1
    public var action: AutomationAction
    public var cwd: String?
    public var name: String?
    public var target: UUID?
    public var beside: UUID?
    public var itemStatus: String?
    public var direction: AutomationDirection?
    public var status: AutomationStatus?
    public var title: String?
    public var path: String?
    public var line: Int?

    public init(action: AutomationAction, cwd: String? = nil, name: String? = nil,
                target: UUID? = nil, beside: UUID? = nil, itemStatus: String? = nil, direction: AutomationDirection? = nil,
                status: AutomationStatus? = nil, title: String? = nil,
                path: String? = nil, line: Int? = nil) {
        self.action = action
        self.cwd = cwd
        self.name = name
        self.target = target
        self.beside = beside
        self.itemStatus = itemStatus
        self.direction = direction
        self.status = status
        self.title = title
        self.path = path
        self.line = line
    }

    public func validate() throws {
        guard version == 1 else { throw AutomationError("Unsupported Nomoo automation protocol version.") }
        switch action {
        case .control:
            guard let control else { throw AutomationError("Missing control command.") }
            try control.validate()
        case .terminal:
            guard let terminal else { throw AutomationError("Missing terminal command.") }
            try terminal.validate()
        case .layout:
            guard let layout else { throw AutomationError("Missing layout command.") }
            try layout.validate()
        case .keybinding:
            guard let keybinding else { throw AutomationError("Missing shortcut command.") }
            try keybinding.validate()
        case .activity:
            guard let activity else { throw AutomationError("Missing notification command.") }
            try activity.validate()
        case .core:
            guard let core else { throw AutomationError("Missing core request.") }
            try core.validate()
        case .workspaceNew:
            if let cwd, !Self.isAbsolutePath(cwd) {
                throw AutomationError("An absolute workspace directory is required.")
            }
            if let name, !Self.isLabel(name, limit: 200) {
                throw AutomationError("The workspace name must be 1–200 characters.")
            }
        case .itemSet:
            guard target != nil, title != nil || itemStatus != nil,
                  title.map({ Self.isLabel($0, limit: 200) }) ?? true,
                  itemStatus.map({ Self.isLabel($0, limit: 40) }) ?? true else { throw AutomationError("Invalid title or status.") }
        case .tabMove:
            guard target != nil, direction != nil, beside != nil else { throw AutomationError("Invalid destination.") }
        case .tabMerge:
            guard target != nil, beside != nil else { throw AutomationError("Missing tab destination.") }
        case .deskFocus, .groupFocus:
            guard target != nil else { throw AutomationError("Missing desk ID.") }
        case .deskNew, .groupNew, .layoutNew, .tabNew:
            break
        case .workspaceList:
            break
        case .paneSplit:
            guard target != nil, direction != nil else {
                throw AutomationError("Splitting requires a target pane and direction.")
            }
        case .notify:
            guard target != nil, status != nil, let title, Self.isLabel(title, limit: 240) else {
                throw AutomationError("A notification requires a target pane, status, and title of 1–240 characters.")
            }
        case .openPath:
            guard let path, Self.isAbsolutePath(path) else { throw AutomationError("An absolute path is required.") }
        case .fileOpen:
            guard target != nil, let path, Self.isAbsolutePath(path) else {
                throw AutomationError("Opening a file requires a target pane and absolute path.")
            }
            if let line, line < 1 { throw AutomationError("Line numbers start at 1.") }
        }
    }

    private static func isAbsolutePath(_ value: String) -> Bool {
        value.hasPrefix("/") && !value.utf8.contains(0)
    }

    static func isLabel(_ value: String, limit: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            value.count <= limit &&
            value.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

public struct AutomationTab: Codable, Sendable {
    public var id: UUID
    public var title: String
    public var status: String
    public var kind: String
    public var deskID: UUID?
    public var layoutID: UUID?
    public var groupID: UUID
    public var paneID: UUID?
    public var layoutTitle: String?
    public var layoutStatus: String?
    public var selected: Bool?
}

public struct AutomationDesk: Codable, Sendable {
    public var id: UUID
    public var title: String
    public var status: String
    public var selected: Bool
    public var tabIDs: [UUID]
}

public struct AutomationWorkspace: Codable, Sendable {
    public var id: UUID
    public var name: String
    public var directory: String
    public var status: String?
    public var desks: [AutomationDesk]?
    public var groups: [AutomationDesk]?
    public var tabs: [AutomationTab]?
    public var windowID: UUID?
    public var paneID: UUID?

    public init(id: UUID, name: String, directory: String, windowID: UUID? = nil, paneID: UUID? = nil) {
        self.id = id
        self.name = name
        self.directory = directory
        self.windowID = windowID
        self.paneID = paneID
    }
}

public struct AutomationReply: Codable, Sendable {
    public var groupID: UUID?
    public var deskID: UUID?
    public var layoutID: UUID?
    public var notices: NoticeResult?
    public var payload: Data?
    public var objects: [CoreObject]?
    public var instance: String?
    public var code: String?
    public var actions: [String]?
    public var success: Bool
    public var message: String?
    public var workspaces: [AutomationWorkspace]?
    public var paneID: UUID?
    public var workspaceID: UUID?

    public init(success: Bool, message: String? = nil, workspaces: [AutomationWorkspace]? = nil,
                paneID: UUID? = nil, workspaceID: UUID? = nil) {
        self.success = success
        self.message = message
        self.workspaces = workspaces
        self.paneID = paneID
        self.workspaceID = workspaceID
    }
}

public struct AutomationError: LocalizedError, Sendable {
    public let errorDescription: String?

    public init(_ message: String) { errorDescription = message }
}

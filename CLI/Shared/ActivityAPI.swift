import Foundation

public struct Notice: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var tabId: String
    public var sessionId: String?
    public var workspaceId: String
    public var deskId: String
    public var source: String
    public var kind: String
    public var title: String
    public var body: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var readAt: Date?
    public var repeatCount = 1
    public var targetState = "live"
    public var systemDelivery = "suppressed"
    public var unread: Bool { readAt == nil && targetState == "live" }
}

public struct NoticeRequest: Codable, Sendable {
    public static let actions = ["list","unread","get","read","clear","focus"]
    public var action: String
    public var id, tab, workspace, kind, title, body, requestId: String?
    public var source, instance, session: String?
    public var silent = false
    public var next = false
    public var read = false
    public var unread = false
    public var limit = 50
    public var offset = 0
    public init(_ action: String) { self.action = action }

    public func validate() throws {
        let bad = AutomationError("Invalid notification command or options.")
        guard kind.map({ ["waiting","done","failed"].contains($0) }) ?? true,
              (1...100).contains(limit), offset >= 0,
              action == "list" || (limit == 50 && offset == 0 && !unread),
              action == "clear" || !read, action == "focus" || !next,
              ["list","unread"].contains(action) || workspace == nil else { throw bad }
        if action == "notify" {
            guard id == nil, kind != nil, let title, AutomationRequest.isLabel(title, limit:240),
                  body.map({ $0.utf8.count <= 1024 && AutomationRequest.isLabel($0, limit:1024) }) ?? true,
                  requestId.map({ AutomationRequest.isLabel($0, limit:128) }) ?? true else { throw bad }
            return
        }
        guard title == nil, body == nil, requestId == nil, !silent else { throw bad }
        if ["list","unread"].contains(action) {
            guard id == nil else { throw bad }
            return
        }
        guard kind == nil, tab == nil || action == "read" else { throw bad }
        switch action {
        case "get": guard id != nil else { throw bad }
        case "focus": guard next != (id != nil) else { throw bad }
        case "read": guard (tab != nil) != (id != nil) else { throw bad }
        case "clear": guard read != (id != nil) else { throw bad }
        default: throw bad
        }
    }
}

public struct NoticeResult: Codable, Sendable {
    public var items: [Notice] = []
    public var unreadNotificationCount = 0
    public var unreadTabCount = 0
    public var affected = 0
    public var total = 0
}

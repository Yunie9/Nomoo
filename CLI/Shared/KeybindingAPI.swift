import Foundation

public struct KeybindingRequest: Codable, Sendable {
    public static let actions = ["list", "get", "set", "check", "reset"]
    public static let scopes = ["app", "activity", "editor"]
    public var action: String
    public var scope: String?
    public var id: String?
    public var key: String?

    public init(_ action: String, scope: String? = nil, id: String? = nil, key: String? = nil) {
        self.action = action
        self.scope = scope
        self.id = id
        self.key = key
    }

    public func validate() throws {
        guard Self.actions.contains(action), scope.map(Self.scopes.contains) ?? true,
              id.map({ AutomationRequest.isLabel($0, limit: 128) }) ?? true,
              key.map({ $0.isEmpty || AutomationRequest.isLabel($0, limit: 100) }) ?? true,
              (action == "check" || ((action == "list") == (id == nil))),
              (key != nil) == (action == "set" || action == "check"),
              action != "check" || key != "" else { throw AutomationError("Invalid keybinding action or arguments.") }
    }
}

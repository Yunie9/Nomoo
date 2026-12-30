import Foundation

/// Interactive navigation and lifecycle operations. All targets are resolved in the host.
public struct ControlRequest: Codable, Sendable {
    public static let cycles = ["workspace","desk","pane","tab"].flatMap { [$0+".next", $0+".prev"] }
    public static let destructive = ["workspace.delete","tab.close","pane.close","desk.close"]
    public static let actions = cycles + destructive + [
        "action.list","action.run","operation.get","workspace.history","workspace.close","workspace.reopen",
        "window.new","window.sidebar","window.fullscreen"
    ]
    public let action: String
    public var target: String?
    public var name: String?
    public var source: String?
    public var instance: String?
    public var session: String?
    public var dryRun = false
    public var yes = false
    public var revision: String?
    public var focus = false

    public init(_ action: String) { self.action = action }

    public func validate() throws {
        let bad = AutomationError("Invalid target or options for \(action). See nomoo help \(action.replacingOccurrences(of: ".", with: " ")).")
        guard Self.actions.contains(action), (action == "action.run") == (name != nil),
              !focus || action == "workspace.reopen",
              !(dryRun && (yes || revision != nil)),
              !yes || Self.destructive.contains(action),
              revision == nil || yes,
              !dryRun || Self.destructive.contains(action) || action == "workspace.close"
        else { throw bad }
        if ["action.list","workspace.history","window.new"].contains(action) {
            guard target == nil else { throw bad }
        } else if ["operation.get","workspace.reopen","workspace.delete"].contains(action) {
            guard let target, !target.isEmpty else { throw bad }
        }
    }
}

public enum CommandCatalog {
    public static var actions: [String] {
        var result = CoreRequest.actions + ["notify"]
        result += NoticeRequest.actions.map { "notification." + $0 }
        result += KeybindingRequest.actions.map { "keybinding." + $0 }
        result += TerminalRequest.actions.map { "terminal." + $0 }
        result += LayoutRequest.actions
        result += ControlRequest.actions
        return result
    }
}

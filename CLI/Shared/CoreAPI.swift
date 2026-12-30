import Foundation

// Private transport payloads. The CLI owns the external JSON format.
public struct CoreRequest: Codable, Sendable {
    public var action: String
    public var kind: CoreKind?
    public var reference: String?
    public var file: String?
    public var cwd: String?
    public var includeRootInputs: Bool?
    public var defaultCWD: Bool?
    public var rootDirectory: String?
    public var clearRoot: Bool?
    public var source: String?
    public var session: String?
    public var instance: String?
    public var scopes: [CoreKind: String] = [:]
    public var title: String?
    public var autoTitle: Bool?
    public var status: String?
    public var metadata: [String: String] = [:]
    public var unset: [String] = []

    public init(_ action: String) { self.action = action }

    public static let objects: [CoreKind] = [.window, .workspace, .desk, .pane, .tab, .session, .split]
    public static let editable: [CoreKind] = [.workspace, .desk, .tab]
    public static let actions = ["here", "tree", "list", "get", "current", "focus", "set", "new", "file.open", "capabilities"]

    public static func parents(for kind: CoreKind) -> [CoreKind] {
        switch kind {
        case .workspace: return [.window]
        case .desk: return [.workspace]
        case .tab: return [.tab, .pane, .desk]
        default: return []
        }
    }

    public func validate() throws {
        if autoTitle == true {
            guard let kind, Self.editable.contains(kind), action == "set", title == nil else {
                throw AutomationError("Use --auto-title only with workspace, desk or tab set and without --title.")
            }
        }
        if rootDirectory != nil || clearRoot == true {
            guard kind == .workspace, action == "set" || action == "new",
                  clearRoot != true || (action == "set" && rootDirectory == nil),
                  rootDirectory.map({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) ?? true
            else { throw AutomationError("Use --root with workspace new/set or --clear-root with workspace set.") }
        }
        if action == "file.open" {
            guard let file, file.hasPrefix("/"), !file.utf8.contains(0), kind == nil, cwd == nil,
                  title == nil, status == nil, metadata.isEmpty, unset.isEmpty, scopes.isEmpty
            else { throw AutomationError("Expected a file path and optional --tab.") }
            return
        }
        guard file == nil else { throw AutomationError("Unexpected file argument.") }
        if action == "new" {
            guard let kind, Self.editable.contains(kind), status == nil, metadata.isEmpty, unset.isEmpty,
                  title.map({ AutomationRequest.isLabel($0, limit: 200) }) ?? true,
                  cwd.map({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) == true,
                  scopes.count <= 1, scopes.keys.allSatisfy({ Self.parents(for: kind).contains($0) })
            else { throw AutomationError("Expected a valid creation target, title and directory.") }
            return
        }
        guard cwd == nil, Self.actions.contains(action), kind != .instance,
              scopes.keys.allSatisfy({ [.window, .workspace, .desk, .pane, .tab].contains($0) }),
              scopes.isEmpty || ["list","tree"].contains(action),
              (action == "set" || (title == nil && status == nil && metadata.isEmpty && unset.isEmpty))
        else { throw AutomationError("Invalid action or options.") }
        guard action == "set" else { return }
        guard let kind, Self.editable.contains(kind),
              rootDirectory != nil || clearRoot == true || title != nil || autoTitle == true || status != nil || !metadata.isEmpty || !unset.isEmpty,
              title.map({ AutomationRequest.isLabel($0, limit: 200) }) ?? true,
              status.map({ $0.isEmpty || AutomationRequest.isLabel($0, limit: 40) }) ?? true,
              Set(unset).isDisjoint(with: metadata.keys), Set(unset).count == unset.count,
              (Array(metadata.keys) + unset).allSatisfy({
                  $0.utf8.count <= 32 && $0.range(of: "^[a-z][a-z0-9_.-]{0,31}\\z", options: .regularExpression) != nil
              }),
              metadata.values.allSatisfy({ $0.utf8.count <= 256 && $0.rangeOfCharacter(from: .controlCharacters) == nil })
        else { throw AutomationError("Invalid title, status or metadata.") }
        _ = try applying(to: [:])
    }

    public func applying(to current: [String:String]) throws -> [String:String] {
        var result = current
        for key in unset { result[key] = nil }
        result.merge(metadata) { _, new in new }
        guard result.count <= 8, result.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= 2048
        else { throw AutomationError("Metadata exceeds 8 pairs or 2048 UTF-8 bytes.") }
        return result
    }
}

public struct CoreObject: Codable, Sendable {
    public var type: CoreKind
    public var id: String
    public var shortId: String?
    public var instanceId: String
    public var windowId: String
    public var workspaceId, deskId, paneId, tabId, sessionId: String?
    public var selectedWorkspaceId, selectedDeskId, selectedTabId, focusedTabId: String?
    public var title, status, kind, path, cwd, rootDirectory: String?
    public var terminalDirectories, fileDirectories: [String]?
    public var selected, visible, focused, unread, loaded: Bool?
    public var metadata: [String:String]?
    public var children: [String]?
    public var layoutRootId, axis: String?
    public var ratio: Double?

    public func reference(_ kind: CoreKind) -> String? {
        if type == kind { return id }
        switch kind {
        case .window: return windowId
        case .workspace: return workspaceId
        case .desk: return deskId
        case .pane: return paneId
        case .tab: return tabId
        case .session: return sessionId
        default: return nil
        }
    }
}

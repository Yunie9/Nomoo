import Foundation

/// Layout mutations are scoped to a workspace. IDs always refer to existing objects.
public struct LayoutRequest: Codable, Sendable {
    public static let actions = [
        "pane.split", "pane.resize", "pane.swap", "pane.merge", "tab.move", "tab.split",
        "layout.export", "layout.check", "layout.apply",
    ]
    public var action: String
    public var source, session, instance: String?
    public var target = "self"
    public var kind: CoreKind = .pane
    public var destination: String?
    public var destinationKind: CoreKind?
    public var direction, title, directory: String?
    public var ratio: Double?
    public var template: String?

    public init(_ action: String) { self.action = action }

    public func validate() throws {
        let invalid = AutomationError("Invalid layout target or options. Use --help for the command syntax.")
        func reference(_ value: String, _ type: CoreKind) -> Bool {
            value == "self" || type.decode(value) != nil
        }
        let split = action == "pane.split" || action == "tab.split"
        let load = action == "layout.apply" || action == "layout.check"
        guard Self.actions.contains(action), reference(target, kind),
              direction.map({ split && ["left","right","up","down"].contains($0) }) ?? true,
              ratio.map({ (split || action == "pane.resize") && (0.1...0.9).contains($0) }) ?? (action != "pane.resize"),
              title.map({ action == "pane.split" && AutomationRequest.isLabel($0, limit:200) }) ?? true,
              directory.map({ (load || action == "pane.split") && $0.hasPrefix("/") && !$0.utf8.contains(0) }) ?? !load,
              (template != nil) == load else { throw invalid }
        switch action {
        case "layout.apply", "layout.check":
            guard kind == .workspace, action == "layout.apply" || target == "self" else { throw invalid }
        case "layout.export":
            guard kind == .desk else { throw invalid }
        case "tab.move", "tab.split":
            guard kind == .tab, let destinationKind, destinationKind == .pane ||
                (action == "tab.move" && destinationKind == .desk),
                let destination, reference(destination, destinationKind) else { throw invalid }
            return
        case "pane.merge", "pane.swap":
            guard kind == .pane, destinationKind == .pane, let destination, reference(destination, .pane) else { throw invalid }
            return
        default:
            guard kind == .pane || (action == "pane.split" && kind == .tab) else { throw invalid }
        }
        guard destination == nil, destinationKind == nil else { throw invalid }
    }
}

import ArgumentParser
import Foundation
import NomooAutomation

struct NomooCommand: ParsableCommand {
    // The installed helper and About window report the same signed metadata.
    // A standalone SwiftPM binary does not belong to any app release.
    private static var applicationVersion: String {
        NomooProfile.applicationBundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    static let configuration = CommandConfiguration(
        commandName: "nomoo",
        abstract: "Control Nomoo workspaces, panes, notifications, and file tools.",
        discussion: CoreCLI.usage,
        version: applicationVersion,
        subcommands: [Workspace.self, Desk.self, Group.self, Layout.self, Tab.self, SetItem.self, Pane.self, Notify.self, File.self]
    )
}

private struct Connection: ParsableArguments {
    @Option(help: "Socket path. Defaults to the calling terminal, then the primary app of this build.")
    var socket: String?

    func request(_ request: AutomationRequest) throws -> AutomationReply {
        let reply = try AutomationSocket.request(request, socketPath: socket)
        guard reply.success else {
            throw AutomationError(reply.message ?? "Nomoo rejected the request.")
        }
        return reply
    }
}

private struct Target: ParsableArguments {
    @Option(help: "Target Tab ID or legacy UUID. Defaults to the calling Tab.")
    var target: String?

    func id() throws -> UUID {
        guard let id = try optionalID() else {
            throw ValidationError("Provide a valid --target pane UUID or run from a Nomoo pane.")
        }
        return id
    }

    func optionalID() throws -> UUID? {
        let env = ProcessInfo.processInfo.environment
        guard let value = target ?? env["NOMOO_TAB_ID"] ?? env["NOMOO_PANE_ID"] else { return nil }
        guard let id = CoreKind.tab.decode(value) else { throw ValidationError("Expected a complete Tab ID or UUID.") }
        return id
    }
}

private struct Workspace: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Manage workspaces.", subcommands: [New.self, List.self])

    struct New: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Create a workspace. --cwd seeds its first terminal.")

        @Option(help: "Directory. Defaults to the current directory.")
        var cwd: String = "."
        @Option(help: "Workspace display name.")
        var name: String?
        @OptionGroup var selection: Target
        @OptionGroup var connection: Connection

        func run() throws {
            let reply = try connection.request(.init(action: .workspaceNew, cwd: try absolutePath(cwd),
                                                     name: name, target: try selection.optionalID()))
            if let id = reply.workspaceID { print(id.uuidString) }
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List workspaces in the connected Nomoo instance.")

        @Flag(help: "Print a JSON array.")
        var json = false
        @OptionGroup var connection: Connection

        func run() throws {
            let reply = try connection.request(.init(action: .workspaceList))
            let workspaces = reply.workspaces ?? []
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                print(String(decoding: try encoder.encode(workspaces), as: UTF8.self))
            } else {
                for workspace in workspaces {
                    print("\(workspace.id.uuidString)\t\(workspace.name)\t\(workspace.directory.debugDescription)")
                }
            }
        }
    }
}

private struct Pane: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Manage terminal panes.", subcommands: [Split.self])

    struct Split: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Split a target pane right or down.")

        @Flag(help: "Split to the right.")
        var right = false
        @Flag(help: "Split below.")
        var down = false
        @OptionGroup var selection: Target
        @OptionGroup var connection: Connection

        func validate() throws {
            guard right != down else { throw ValidationError("Choose either --right or --down.") }
        }

        func run() throws {
            let reply = try connection.request(.init(action: .paneSplit, target: selection.id(),
                                                     direction: right ? .right : .down))
            if let id = reply.paneID { print(id.uuidString) }
        }
    }
}

private enum StatusOption: String, ExpressibleByArgument {
    case done, failed

    var status: AutomationStatus { self == .done ? .done : .failed }
}

private struct Notify: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Send a notification to a terminal pane.")

    @Option(help: "Task status.")
    var status: StatusOption
    @Option(help: "Notification title.")
    var title: String
    @OptionGroup var selection: Target
    @OptionGroup var connection: Connection

    func run() throws {
        _ = try connection.request(.init(action: .notify, target: selection.id(), status: status.status, title: title))
    }
}

private struct File: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Open files from the terminal.", subcommands: [Open.self])

    struct Open: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Open a file in the target pane's workspace.")

        @Argument(help: "Absolute path or path relative to this command's current directory.")
        var path: String
        @Option(help: "Line number starting at 1.")
        var line: Int?
        @OptionGroup var selection: Target
        @OptionGroup var connection: Connection

        func run() throws {
            let reply = try connection.request(.init(action: .fileOpen, target: selection.id(),
                                             path: absolutePath(path), line: line))
            if let id = reply.paneID { print(id.uuidString) }
        }
    }
}

private func absolutePath(_ path: String) throws -> String {
    guard !path.isEmpty else { throw ValidationError("A path is required.") }
    return path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
}

extension CoreCLI {
    static func openPath(_ operand: String) throws {
        let path = try absolutePath((operand as NSString).expandingTildeInPath)
        let target = try Target.parseCLI([]).optionalID()
        _ = try CLIOptions.parseCLI([]).perform(.init(action: .openPath, target: target, path: path))
    }
}

private struct SetItem: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "set", abstract: "Update a workspace, desk or tab by UUID.")
    @OptionGroup var connection: Connection
    @OptionGroup var selection: Target
    @Option var title: String?
    @Option var status: String?
    func run() throws {
        let id: UUID
        if let target = selection.target, let typed = CoreRequest.editable.compactMap({ $0.decode(target) }).first {
            id = typed
        } else { id = try selection.id() }
        _ = try connection.request(.init(action: .itemSet, target: id, itemStatus: status, title: title))
    }
}

private struct Group: ParsableCommand {
    static let configuration = CommandConfiguration(shouldDisplay: false, subcommands: [Desk.New.self, Desk.List.self, Desk.Focus.self])
}

private struct Desk: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Manage desks.", subcommands: [New.self, List.self, Focus.self])

    struct New: ParsableCommand {
        @OptionGroup var connection: Connection
        @OptionGroup var selection: Target
        func run() throws {
            let reply = try connection.request(.init(action: .deskNew, target: selection.optionalID()))
            guard let id = reply.deskID else { throw AutomationError("Missing desk ID.") }
            print(id.uuidString)
        }
    }

    struct List: ParsableCommand {
        @OptionGroup var connection: Connection
        func run() throws {
            let workspaces = try connection.request(.init(action: .workspaceList)).workspaces ?? []
            for workspace in workspaces {
                for group in workspace.desks ?? [] {
                    print("\(group.id)\t\(workspace.name)\t\(group.title)\t\(group.status)")
                }
            }
        }
    }

    struct Focus: ParsableCommand {
        @OptionGroup var connection: Connection
        @Argument var id: String
        func run() throws {
            guard let target = CoreKind.desk.decode(id) else { throw ValidationError("Expected a desk ID.") }
            _ = try connection.request(.init(action: .deskFocus, target: target))
        }
    }
}

private struct Layout: ParsableCommand {
    static let configuration = CommandConfiguration(shouldDisplay: false, subcommands: [New.self])

    struct New: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Create a layout and print its UUID.")
        @OptionGroup var connection: Connection
        @OptionGroup var selection: Target

        func run() throws {
            let reply = try connection.request(.init(action: .layoutNew, target: selection.optionalID()))
            guard let id = reply.layoutID else { throw AutomationError("The app did not return a layout ID.") }
            print(id.uuidString)
        }
    }
}

private struct Tab: ParsableCommand {
    static let configuration = CommandConfiguration(subcommands: [New.self, Move.self])
    struct New: ParsableCommand {
        @Flag(help: .hidden) var layout = false
        @OptionGroup var connection: Connection
        @OptionGroup var selection: Target
        func run() throws {
            let result = try connection.request(.init(action: layout ? .layoutNew : .tabNew, target: selection.optionalID()))
            if let id = result.paneID { print(id.uuidString) }
        }
    }
    struct Move: ParsableCommand {
        @OptionGroup var connection: Connection
        @OptionGroup var selection: Target
        @Option var beside: String
        @Flag(help: "Join the destination pane.") var merge = false
        @Flag var down = false
        func run() throws {
            guard let destination = CoreKind.tab.decode(beside) else { throw ValidationError("Expected a tab ID.") }
            _ = try connection.request(.init(action: merge ? .tabMerge : .tabMove, target: selection.id(), beside: destination,
                                             direction: down ? .down : .right))
        }
    }
}

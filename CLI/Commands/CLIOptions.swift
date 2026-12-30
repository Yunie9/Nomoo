import ArgumentParser
import Foundation
import NomooAutomation

extension ParsableArguments {
    static func parseCLI(_ arguments: [String]) throws -> Self {
        do { return try parse(arguments) }
        catch { throw AutomationError(message(for: error)) }
    }
}

struct CLIRequestError: Error {
    let code: String
    let message: String
    var retryable = false
}

private extension AutomationRequest {
    // Losing the reply does not imply the host skipped the operation.
    // Only known read-only requests are safe for a caller to repeat.
    var safeToRetry: Bool {
        switch action {
        case .core: ["here", "tree", "get", "list", "current", "capabilities"].contains(core?.action)
        case .activity: ["get", "list", "unread"].contains(activity?.action)
        case .terminal: TerminalRequest.queries.contains(terminal?.action ?? "")
        case .keybinding: ["list", "get", "check"].contains(keybinding?.action)
        case .layout: ["layout.check", "layout.export"].contains(layout?.action)
        case .control: ["action.list", "workspace.history", "operation.get"].contains(control?.action)
        default: false
        }
    }
}

/// Shared by every v2 command. Validate output options before reading stdin or modifying state.
struct CLIOptions: ParsableArguments {
    @Flag var json = false
    @Flag var quiet = false
    @Option var field: String?
    @Option var socket: String?

    func validate() throws {
        guard [json, quiet, field != nil].filter({ $0 }).count <= 1 else {
            throw ValidationError("Choose one of --json, --field or --quiet.")
        }
        if let field, field.components(separatedBy: ".").contains(where: \.isEmpty) {
            throw ValidationError("Expected a field path such as tab.id or 0.title.")
        }
    }

    static func preflight(_ request: AutomationRequest) throws {
        try request.validate()
        guard try JSONEncoder().encode(request).count <= AutomationSocket.requestLimit else {
            throw CLIRequestError(code: "TOO_LARGE", message: "Command exceeds the local request limit.")
        }
    }

    func perform(_ request: AutomationRequest, deadline: DispatchTime = .distantFuture) throws -> AutomationReply {
        try Self.preflight(request)
        let reply: AutomationReply
        do {
            reply = try AutomationSocket.request(request, socketPath: socket, deadline: deadline)
        } catch {
            throw CLIRequestError(code: error is AutomationSocket.Timeout ? "TIMEOUT" : "UNREACHABLE",
                                  message: error.localizedDescription,
                                  retryable: request.safeToRetry)
        }
        guard reply.success else {
            throw CLIRequestError(code: reply.code ?? "UNSUPPORTED", message: reply.message ?? "Request rejected.")
        }
        return reply
    }
}

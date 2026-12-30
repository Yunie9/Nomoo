import ArgumentParser
import Foundation
import NomooAutomation

private struct BindingOptions: ParsableArguments {
    @Argument var arguments: [String] = []
    @Option var scope: String?
    @OptionGroup var common: CLIOptions
}

extension CoreCLI {
    static let keybindingUsage = """
    nomoo keybinding list [--scope app|activity|editor]
    nomoo keybinding get ID | set ID KEY | reset ID | check [ID] KEY
    Optional --scope app|activity|editor and --json, --field PATH or --quiet.
    Examples: nomoo keybinding check splitRight alt+cmd+r
              nomoo keybinding set splitRight cmd+d
              nomoo keybinding set editor.action.commentLine "cmd+k cmd+c"
    Empty KEY clears an app binding or removes an editor override.
    """

    static func keybinding(_ args:[String]) throws {
        let input = try BindingOptions.parseCLI(args)
        var parts = input.arguments[...]
        guard let action = parts.popFirst() else { throw AutomationError(keybindingUsage) }
        let key = action == "set" || action == "check" ? parts.popLast() : nil
        let id = parts.popFirst()
        guard parts.isEmpty else { throw AutomationError(keybindingUsage) }
        var request = AutomationRequest(action:.keybinding)
        request.keybinding = KeybindingRequest(action, scope:input.scope, id:id, key:key)
        let data = try exchange(request, input.common)
        func line(_ item:[String:Any]) -> String {
            let keys = (item["key"] as? String) ?? ""
            let shortcut = keys.isEmpty ? (item["defaultKey"] == nil ? "(editor default)" : "(unbound)") : keys
            return [item["scope"] as? String ?? "",item["id"] as? String ?? "",shortcut,
                    item["title"] as? String ?? ""].joined(separator:"\t")
        }
        let text: String
        if let list = data as? [[String:Any]] { text = list.map(line).joined(separator:"\n") }
        else if let item = data as? [String:Any] {
            if action == "check" {
                let reason = item["reason"] as? String ?? "Available"
                text = ([reason] + ((item["conflicts"] as? [[String:Any]]) ?? []).map(line)).joined(separator:"\n")
            } else { text = line(item) }
        } else { throw AutomationError("Invalid keybinding response.") }
        try output(data, input.common, text:text)
    }
}

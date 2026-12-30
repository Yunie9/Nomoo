import ArgumentParser
import Foundation
import NomooAutomation

private struct ControlOptions: ParsableArguments {
    @Argument var operands: [String] = []
    @Option var tab: String?
    @Flag var dryRun = false
    @Flag var yes = false
    @Option var ifRevision: String?
    @Flag var focus = false
    @OptionGroup var common: CLIOptions
}

extension CoreCLI {
    static func control(_ args:[String]) throws {
        let parsed = try ControlOptions.parseCLI(Array(args.dropFirst(2)))
        var q = ControlRequest(args.prefix(2).joined(separator:"."))
        guard parsed.operands.count <= 1, q.action == "action.run" || parsed.tab == nil else {
            throw AutomationError(controlUsage)
        }
        if q.action == "action.run" {
            q.name = parsed.operands.first
            q.target = parsed.tab
        } else { q.target = parsed.operands.first }
        let env = ProcessInfo.processInfo.environment
        q.source = env["NOMOO_TAB_ID"] ?? env["NOMOO_PANE_ID"]
        q.instance = env["NOMOO_INSTANCE_ID"]
        q.session = env["NOMOO_SESSION_ID"]
        q.dryRun = parsed.dryRun
        q.yes = parsed.yes
        q.revision = parsed.ifRevision
        q.focus = parsed.focus
        var request = AutomationRequest(action:.control)
        request.control = q
        let data = try exchange(request, parsed.common)
        let text: String
        if let list = data as? [[String:Any]] {
            text = list.map {
                let fields = [$0["id"],$0["title"],$0["shortcut"]].compactMap { $0 as? String }
                return fields.joined(separator:"\t")
            }.joined(separator:"\n")
        } else if let info = data as? [String:Any], let id = info["id"] as? String, !q.dryRun {
            text = [id,info["state"] as? String].compactMap { $0 }.joined(separator:"\t")
        } else { text = try encode(data) }
        try output(data,parsed.common,text:text)
    }
}

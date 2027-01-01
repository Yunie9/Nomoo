import ArgumentParser
import Foundation
import NomooAutomation

struct Options: ParsableArguments {
    @Argument var arguments: [String] = []
    @Option var window: String?
    @Option var workspace: String?
    @Option var desk: String?
    @Option var pane: String?
    @Option var tab: String?
    @Option var kind: String?
    @Option var body: String?
    @Option(name: .customLong("request-id")) var requestID: String?
    @Option var offset: Int?
    @Option var limit: Int?
    @Flag var next = false
    @Flag var silent = false
    @Flag var unread = false
    @Flag var read = false
    @Option var placement: String?
    @Option var cwd: String?
    @Option var root: String?
    @Flag var clearRoot = false
    @Flag var autoTitle = false
    @Option var title: String?
    @Option var status: String?
    @Option var meta: [String] = []
    @Option var unsetMeta: [String] = []
    @OptionGroup var common: CLIOptions
}

@main
enum CoreCLI {
    static let usage = """
    Core commands: here, tree, list, get ID, focus ID, capabilities, schema.
    nomoo [--api 2] <window|workspace|desk|pane|tab|session|split> list|current|get ID|focus ID
    \(setUsage("<workspace|desk|tab>"))
    nomoo --api 2 <workspace|desk|tab> new [--title NAME] [--cwd DIR] [--window|--workspace|--desk|--pane|--tab ID]
    nomoo --api 2 workspace new [--root DIR] [--cwd DIR] [--window ID] [--title NAME]
    nomoo workspace set <self|ID> --root DIR | --clear-root
    nomoo --api 2 file open PATH [--tab ID] [--placement right]  (hidden Desk)
    nomoo --api 2 notify [--tab ID] --kind waiting|done|failed --title TEXT [--body TEXT] [--silent] [--request-id ID]
    nomoo notification list [--workspace ID] [--tab ID] [--kind KIND] [--unread] [--limit N] [--offset N]
    nomoo notification unread | get ID | read ID | read --tab ID | focus ID | focus --next | clear ID | clear --read
    Use self for the calling Tab or its parent. Queries also accept focused.
    List/tree filters: --window ID --workspace ID --desk ID --pane ID --tab ID.
    Output: --json | --field PATH | --quiet. Use --api 2 for legacy command names.
    """
    static let codes: [String:Int32] = ["NO_UNREAD":3,"INVALID_ARGUMENT":64, "NO_CONTEXT":3, "TARGET_GONE":3,
        "UNSUPPORTED":4, "DENIED":5, "CONFIRMATION_REQUIRED":6, "CONFLICT":7, "BUSY":7,
        "AMBIGUOUS":7, "TIMEOUT":8, "UNREACHABLE":9, "TOO_LARGE":10]

    static func main() {
        // Explicitly addressing Dev from a release terminal is like calling it
        // from an external shell. Never forward the release socket or self IDs.
        if (CommandLine.arguments[0] as NSString).lastPathComponent == "nomoo-dev",
           NomooProfile.current == .development, getenv("NOMOO_PROFILE").map({ String(cString: $0) }) == "release" {
            TerminalContext.clearInheritedEnvironment()
        }
        var args = Array(CommandLine.arguments.dropFirst())
        if args == ["__terminal_exec"] { return terminalExec() }
        let explicit = args.first == "--api"
        if explicit {
            args.removeFirst()
            guard args.first == "2" else { fail("UNSUPPORTED", "Expected --api 2.", args.contains("--json")) }
            args.removeFirst()
        }
        let first = args.first ?? ""
        let second = args.dropFirst().first ?? ""
        let flags = args.prefix(while: { $0 != "--" })
        let json = flags.contains("--json")
        do {
            if first == "help" || flags.contains("-h") || flags.contains("--help") || args.isEmpty {
                var path = Array(flags)
                if first != "help" {
                    // --help is local even after operands, and never consumes a spawned program's argv.
                    path = Array(flags.prefix(while: { !$0.hasPrefix("-") }).prefix(verbs[first] == nil ? 1 : 2))
                }
                try help(path, json:json)
                return
            }
            // Only the interactive, single-operand form is a path. Keep
            // command names and all explicit API calls on their usual routes.
            if !explicit, args.count == 1, !first.hasPrefix("-"), helpTopics[first] == nil {
                return try openPath(first)
            }
            // ArgumentParser keeps the last scalar value. A duplicated target or
            // guard must never silently redirect input, focus or a destructive action.
            var seen = Set<String>()
            for option in flags where option.hasPrefix("--") {
                let key = String(option.prefix { $0 != "=" })
                if ["--meta", "--unset-meta", "--json", "--quiet"].contains(key) { continue }
                guard seen.insert(key).inserted else { throw AutomationError("Duplicate option \(key).") }
            }
            let path = first + "." + second
            if path == "workspace.root" { return try workspaceRoot(Array(args.dropFirst(2))) }
            if first == "completion" { return try completion(Array(args.dropFirst())) }
            if first == "batch" { return try batch(Array(args.dropFirst())) }
            if first == "terminal" { return try terminal(Array(args.dropFirst())) }
            if first == "keybinding" { return try keybinding(Array(args.dropFirst())) }
            if ControlRequest.actions.contains(path) { return try control(args) }
            if LayoutRequest.actions.contains(path) {
                let old = ["pane.split","tab.move"].contains(path) &&
                    flags.contains(where: { ["--target","--beside","--right","--down","--merge"].contains($0) ||
                       $0.hasPrefix("--target=") || $0.hasPrefix("--beside=") })
                if explicit || !old { return try layout(args) }
            }
            let typed = CoreKind(rawValue: first)
            let legacy = ["workspace list","desk list","desk focus"].contains(first + " " + second)
            let direct = ["here","tree","list","get","focus","capabilities","schema","notification"].contains(first)
            let modern = (first == "notify" && flags.contains { $0 == "--kind" || $0.hasPrefix("--kind=") })
                || (second == "new" && typed != nil && flags.contains { ["--json","--field","--quiet","--title","--root","--window","--workspace","--desk","--pane","--tab"].contains(String($0.prefix { $0 != "=" })) })
                || (first == "file" && second == "open" && flags.contains { ["--json","--field","--quiet","--tab","--placement"].contains(String($0.prefix { $0 != "=" })) })
            if !explicit && !direct && !modern && (typed == nil || legacy || second == "new" || !CoreRequest.actions.contains(second)) {
                if json && !(first == "workspace" && second == "list") {
                    throw AutomationError("Unknown command or unsupported --json option. Use nomoo help.")
                }
                return NomooCommand.main(args)
            }
            try run(Options.parseCLI(args))
        } catch let error as CLIRequestError {
            fail(error.code, error.message, json, retryable: error.retryable)
        } catch {
            fail("INVALID_ARGUMENT", error.localizedDescription, json)
        }
    }

    static func exchange(_ request: AutomationRequest, _ opts: CLIOptions,
                         deadline: DispatchTime = .distantFuture) throws -> Any {
        let reply = try opts.perform(request, deadline: deadline)
        guard let payload = reply.payload else { throw AutomationError("No result returned by Nomoo.") }
        return try JSONSerialization.jsonObject(with:payload,options:.fragmentsAllowed)
    }

    static func encode(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value,
            options: [.sortedKeys,.withoutEscapingSlashes,.fragmentsAllowed]), as: UTF8.self)
    }

    static func fail(_ code: String, _ message: String, _ json: Bool, retryable: Bool = false) -> Never {
        if json {
            let error: [String:Any] = ["code":code,"message":message,"retryable":retryable]
            print((try? encode(["api":2,"requestId":UUID().uuidString,"ok":false,"error":error])) ?? "{}")
        } else { FileHandle.standardError.write(Data("nomoo: \(message)\n".utf8)) }
        exit(codes[code] ?? 1)
    }

    private struct RootOptions: ParsableArguments {
        @Argument var id: String?
        @Flag var explain = false
        @OptionGroup var common: CLIOptions
    }

    private static func workspaceRoot(_ args: [String]) throws {
        let options = try RootOptions.parseCLI(args)
        let env = ProcessInfo.processInfo.environment
        var query = CoreRequest("get")
        query.kind = .workspace
        query.reference = options.id ?? (env["NOMOO_TAB_ID"] == nil ? "focused" : "self")
        query.source = env["NOMOO_TAB_ID"] ?? env["NOMOO_PANE_ID"]
        query.instance = env["NOMOO_INSTANCE_ID"]
        query.session = env["NOMOO_SESSION_ID"]
        query.includeRootInputs = true
        var request = AutomationRequest(action:.core)
        request.core = query
        guard let row = try options.common.perform(request).objects?.first,
              let terminals = row.terminalDirectories, let files = row.fileDirectories else {
            throw AutomationError("Workspace directory inputs unavailable. Update Nomoo.")
        }
        let value = WorkspaceRootResolver.inspect(fixed:row.rootDirectory,terminals:terminals,files:files)
        var data = try JSONSerialization.jsonObject(with:JSONEncoder().encode(value)) as! [String:Any]
        if value.root == nil { data["root"] = NSNull() }
        let details = [value.mode, value.reason, value.source] + value.directories +
            value.projects.map { $0 + "  " + (value.markers[$0] ?? "-") }
        try output(data,options.common,text:options.explain ? ([value.root ?? "—"] + details).joined(separator:"\n") : value.root ?? "")
    }

    private static func run(_ opts: Options) throws {
        var args = opts.arguments[...]
        if args.first == "notify" || args.first == "notification" { return try notices(opts) }
        guard opts.kind == nil, opts.body == nil, opts.requestID == nil, opts.offset == nil, opts.limit == nil,
              !opts.next, !opts.silent, !opts.unread, !opts.read else { throw AutomationError(usage) }
        let open = args.starts(with: ["file","open"])
        if open { args = args.dropFirst(2) }
        let kind = open ? nil : args.first.flatMap(CoreKind.init(rawValue:))
        if kind != nil { args = args.dropFirst() }
        guard let action = open ? "file.open" : args.popFirst(),
              args.count == (["get","set","focus","file.open"].contains(action) ? 1 : 0),
              kind == nil || ["list","get","set","current","focus","new"].contains(action),
              kind != nil || !["current","set","new"].contains(action)
        else { throw AutomationError(usage) }
        let env = ProcessInfo.processInfo.environment
        var q = CoreRequest(action)
        q.kind = kind
        q.reference = args.first
        q.source = env["NOMOO_TAB_ID"] ?? env["NOMOO_PANE_ID"]
        q.session = env["NOMOO_SESSION_ID"]
        q.instance = env["NOMOO_INSTANCE_ID"]
        q.scopes = [CoreKind.window: opts.window, .workspace: opts.workspace, .desk: opts.desk,
                    .pane: opts.pane, .tab: opts.tab].compactMapValues { $0 }
        if open, let file = args.first, !file.isEmpty, opts.placement == nil || opts.placement == "right" {
            q.file = URL(fileURLWithPath: file).standardizedFileURL.path
            q.reference = q.scopes.removeValue(forKey: .tab)
        } else if opts.placement != nil || open { throw AutomationError("Expected PATH and optional --placement right.") }
        if action == "new" {
            guard opts.cwd?.isEmpty != true else { throw AutomationError("Expected a working directory.") }
            q.defaultCWD = opts.cwd == nil
            q.cwd = URL(fileURLWithPath: opts.cwd ?? ".", isDirectory: true).standardizedFileURL.path
        } else { q.cwd = opts.cwd }
        if let root = opts.root {
            guard !root.isEmpty else { throw AutomationError("Expected a root directory.") }
            q.rootDirectory = URL(fileURLWithPath:root,isDirectory:true).absoluteURL.standardized.path
        }
        if opts.clearRoot { q.clearRoot = true }
        q.title = opts.title
        if opts.autoTitle { q.autoTitle = true }
        q.status = opts.status
        q.unset = opts.unsetMeta
        for pair in opts.meta {
            guard let split = pair.firstIndex(of: "=") else { throw AutomationError("Expected --meta KEY=VALUE.") }
            let key = String(pair[..<split])
            guard q.metadata[key] == nil else { throw AutomationError("Duplicate metadata key.") }
            q.metadata[key] = String(pair[pair.index(after: split)...])
        }
        if action == "schema" {
            q.action = "capabilities"
            try q.validate()
            let data: [String:Any] = ["actions":CommandCatalog.actions,"types":CoreRequest.objects.map(\.rawValue),
                "editable":CoreRequest.editable.map(\.rawValue),"usage":usage,"commands":helpTopics,"exitCodes":codes,"clientCommands":["batch","completion","help","schema"]]
            try output(data, opts.common, text: usage)
            return
        }
        var request = AutomationRequest(action: .core)
        request.core = q
        let reply = try opts.common.perform(request)
        if action == "capabilities" {
            let actions = reply.actions ?? []
            try output(["instanceId":reply.instance ?? "", "apiVersions":[1,2],"actions":actions], opts.common,
                       text: actions.joined(separator: " "))
            return
        }
        let rows = reply.objects ?? []
        let objects = try serializedObjects(rows)
        if action == "new" || open {
            var result = [String:Any]()
            for (item, object) in zip(rows, objects) { result[item.type.rawValue] = object }
            try output(result, opts.common, text: rows.first { $0.type == (kind ?? .tab) }?.id ?? "")
            return
        }
        let many = ["tree","list"].contains(action)
        let data: Any = many ? objects as Any : objects.first ?? [:]
        if action == "here", let row = rows.first {
            let path = [row.windowId,row.workspaceId,row.deskId,row.paneId,row.id,row.sessionId].compactMap { $0 }
            try output(data, opts.common, text: path.joined(separator: "  "))
            return
        }
        let displayed = action == "tree" ? rows.filter { [.window,.workspace,.desk,.tab].contains($0.type) } : rows
        let lines = displayed.map { item in
            let level: [CoreKind:Int] = [.workspace:1,.desk:2,.tab:3]
            let indent = action == "tree" ? String(repeating:"  ",count:level[item.type] ?? 0) : ""
            return indent + [item.shortId ?? item.id, item.title, item.status].compactMap { $0 }.joined(separator:"\t")
        }
        try output(data, opts.common, text: lines.joined(separator:"\n"))
    }

    static func serializedObjects(_ rows: [CoreObject]) throws -> [[String: Any]] {
        guard var objects = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rows)) as? [[String:Any]]
        else { throw AutomationError("Invalid object response.") }
        for index in rows.indices where rows[index].type == .workspace && rows[index].rootDirectory == nil {
            objects[index]["rootDirectory"] = NSNull()
        }
        return objects
    }

    static func output(_ data: Any, _ opts: CLIOptions, text: String) throws {
        if opts.quiet { return }
        if opts.json {
            print(try encode(["api":2,"ok":true,"requestId":UUID().uuidString,"data":data]))
        } else if let field = opts.field {
            var value = data
            for part in field.components(separatedBy: ".") {
                if let dict = value as? [String:Any], let next = dict[part] { value = next }
                else if let list = value as? [Any], let index = Int(part), list.indices.contains(index) { value = list[index] }
                else { throw AutomationError("Command completed, but no result field matched: " + field) }
            }
            if let string = value as? String { print(string) }
            else { print(try encode(value)) }
        } else if !text.isEmpty { print(text) }
    }
}

import Foundation
import NomooAutomation

extension CoreCLI {
    static func setUsage(_ name: String) -> String {
        var line = "nomoo \(name) set <self|ID> [--title TEXT | --auto-title] [--status VALUE] [--meta KEY=VALUE] [--unset-meta KEY]"
        if name == "workspace" { line += " [--root DIR | --clear-root]" }
        return line
    }

    static let controlUsage = """
    nomoo action list | action run ACTION [--tab ID]
    nomoo workspace|desk|pane|tab next|prev [ID]
    nomoo workspace history | workspace reopen ID [--focus] | workspace close [ID] [--dry-run]
    nomoo tab|pane|desk close [ID] --dry-run
    nomoo workspace delete ID --dry-run
    Repeat a destructive action with --yes --if-revision REV from its preview.
    nomoo operation get ID
    nomoo window new | window sidebar [ID] | window fullscreen [ID]
    """
    static let batchUsage = """
    nomoo batch [FILE|-] [--continue-on-error] [--json]
    Ordered JSON array of {id,action,params}. Reference earlier results using {"$ref":"dev.desk.id"}.
    Example: [{"id":"dev","action":"desk.new","params":{"workspace":"self","title":"Dev"}}]
    Supports workspace/desk/tab new, set, get, focus, file.open and notify. No rollback.
    """

    static var verbs: [String:[String]] {
        var groups = ["terminal":TerminalRequest.actions, "keybinding":KeybindingRequest.actions,
                      "notification":NoticeRequest.actions, "completion":["bash","zsh","fish"],
                      "file":["open"], "group":["new","focus","list"]]
        for kind in CoreRequest.objects {
            var actions = ["list","get"]
            if kind != .split { actions += ["focus","current"] }
            if CoreRequest.editable.contains(kind) { actions += ["new","set"] }
            if kind == .workspace { actions.append("root") }
            groups[kind.rawValue] = actions
        }
        for name in ControlRequest.actions + LayoutRequest.actions + ["layout.new"] {
            let parts = name.components(separatedBy:".")
            groups[parts[0], default:[]].append(parts[1])
        }
        return groups
    }

    static var helpTopics: [String:String] {
        let legacy = "Legacy: workspace new --name NAME, desk/tab new --target ID, pane split --target TAB --right|--down, tab move --target TAB --beside TAB, notify --status done|failed --title TITLE."
        var topics = [
            "terminal":terminalUsage, "keybinding":keybindingUsage, "batch":batchUsage,
            "completion":"nomoo completion bash|zsh|fish   Print completions to stdout. No profile changes.",
            "layout":layoutUsage + "\nLegacy: layout new [--target TAB] creates a Desk.",
            "group":"Legacy alias for desk. Use nomoo desk list|new|focus.",
            "set":"Legacy: nomoo set --target UUID [--title TEXT] [--status VALUE]. See workspace, desk or tab set.",
            "notify":"nomoo notify --kind waiting|done|failed --title TEXT [--tab ID] [--body TEXT] [--silent] [--request-id ID]\nLegacy: nomoo notify --status done|failed --title TEXT [--target TAB]",
            "notification":usage.split(separator:"\n").filter { $0.hasPrefix("nomoo notification") }.joined(separator:"\n"),
            "file":"nomoo FILE[:LINE]   Open in the foreground. Use ./NAME for command names.\nnomoo --api 2 file open PATH [--tab ID] [--placement right]   Open in a hidden Desk\nLegacy: nomoo file open PATH [--target ID] [--line N]   Foreground",
            "action":"nomoo action list | action run ACTION [--tab ID]\nRun a foreground UI action in the current Tab. No synthetic keystrokes.",
            "operation":"nomoo operation get ID   Check a close or delete operation.",
            "here":"nomoo here   Show the calling Tab, current parents and session.",
            "tree":"nomoo tree [--window ID] [--workspace ID] [--desk ID] [--pane ID] [--tab ID]",
            "list":"nomoo list [--workspace ID] [--desk ID]   List tabs in the caller's workspace or explicit scope.",
            "get":"nomoo get ID   Show one object by typed ID or unique short ID.",
            "focus":"nomoo focus ID   Bring a workspace, desk, pane, tab or session to the foreground.",
            "capabilities":"nomoo capabilities   Query the connected Nomoo instance.",
            "schema":"nomoo schema --json   Print the local command catalog and exit codes.",
            "help":"nomoo help [COMMAND [SUBCOMMAND]] [--json]"
        ]
        for kind in CoreRequest.objects {
            let name = kind.rawValue
            var lines = ["nomoo \(name) " + (verbs[name] ?? []).joined(separator:"|"),
                         "nomoo --api 2 \(name) list [--window ID] [--workspace ID] [--desk ID] [--pane ID] [--tab ID]",
                         "nomoo \(name) get ID"]
            if kind != .split { lines += ["nomoo \(name) current | nomoo --api 2 \(name) focus ID"] }
            if CoreRequest.editable.contains(kind) {
                lines.append("nomoo --api 2 \(name) new [--title TEXT] [--cwd DIR] " +
                    CoreRequest.parents(for:kind).map { "[--\($0.rawValue) ID]" }.joined(separator:" "))
                lines.append(setUsage(name))
                lines.append("Use nomoo \(name) set self --auto-title to restore the automatic title for the calling terminal's \(name).")
            }
            if kind == .workspace { lines.append("nomoo workspace root [ID] [--explain] [--json]") }
            if kind == .workspace { lines.append("workspace new also accepts --root DIR.") }
            if [.tab,.pane].contains(kind) { lines.append(layoutUsage) }
            if [.workspace,.desk,.pane,.tab,.window].contains(kind) { lines.append(controlUsage) }
            lines.append(legacy)
            topics[name] = lines.joined(separator:"\n")
        }
        return topics
    }

    static func help(_ args:[String], json:Bool) throws {
        var parts = args.filter { !["--help","-h","--json"].contains($0) }
        if parts.first == "help" { parts.removeFirst() }
        let topics = helpTopics
        let commands = topics.keys.sorted()
        let common = "Use --json, --quiet or --field PATH. Use --api 2 before the command for v2 semantics.\nself follows the calling terminal. Use full IDs for scripts. Run nomoo help COMMAND for details."
        let name = parts.first ?? "nomoo"
        let description: String
        if parts.isEmpty {
            description = """
            Nomoo · workspaces, terminals, notifications and automation
            Usage: nomoo [--api 2] COMMAND [OPTIONS]
                   nomoo DIR | FILE[:LINE]    Open in the foreground (e.g. nomoo . or nomoo README.md:12)
                   Use ./NAME for a path that matches a command.

              Inspect      here  tree  list  get  focus  schema  capabilities
              Organize     window  workspace  desk  pane  split  tab  session  layout
              Automate     terminal  file  notify  notification  batch  operation
              Customize    keybinding  action  completion  help

            \(common)
            Legacy commands retain their previous behavior and output, including workspace list and desk list.
            """
        } else {
            guard let topic = topics[name], parts.count <= 2, parts.count == 1 || verbs[name]?.contains(parts[1]) == true
            else { throw AutomationError("Unknown command. Use nomoo help.") }
            if parts.last == "set", let kind = CoreKind(rawValue: name), CoreRequest.editable.contains(kind) {
                description = """
                \(setUsage(name))
                self targets the calling terminal's current \(name), even when another Tab has focus.
                Outside Nomoo, use the full \(name) ID. Specify at least one change.

                nomoo \(name) set self --title "Review"
                nomoo \(name) set self --auto-title
                nomoo \(name) set self --status running
                Output options: --json, --quiet, --field PATH
                """
            } else {
                description = topic + "\n" + common
            }
        }
        if json {
            let opts = try CLIOptions.parseCLI(["--json"])
            try output(["command":parts.joined(separator:" "), "usage":description,
                        "subcommands":parts.isEmpty ? commands : verbs[name] ?? [], "exitCodes":codes],opts,text:"")
        } else { print(description) }
    }

    static func completion(_ args:[String]) throws {
        guard args.count == 1 else { throw AutomationError("Expected bash, zsh or fish.") }
        let commands = helpTopics.keys.sorted().joined(separator:" ")
        let families = verbs.sorted { $0.key < $1.key }
        let editable = CoreRequest.editable.map(\.rawValue).joined(separator: "|")
        switch args[0] {
        case "fish":
            print("complete -c nomoo -n '__fish_use_subcommand' -a '\(commands)'")
            for (key, values) in families {
                let condition = values.contains("set") ? "; and not __fish_seen_subcommand_from set" : ""
                print("complete -c nomoo -n '__fish_seen_subcommand_from \(key)\(condition)' -a '\(values.joined(separator:" "))'")
            }
            print(#"complete -c nomoo -n 'string match -rq " (\#(editable)) set\z" (string join " " (commandline -opc))' -f -a self"#)
        case "zsh", "bash":
            let zsh = args[0] == "zsh"
            if zsh { print("#compdef nomoo") }
            print("_nomoo_complete() {")
            print(zsh ? "  local i=2 choices current=$CURRENT" : "  local i=1 choices current=$COMP_CWORD")
            let token = zsh ? "$words[i]" : "$" + "{COMP_WORDS[i]}"
            let verb = zsh ? "$words[i+1]" : "$" + "{COMP_WORDS[i+1]}"
            print("  [[ \"\(token)\" == --api ]] && (( i += 2 ))")
            print("  if (( current == i )); then choices='\(commands)'\n  elif (( current == i + 1 )); then\n    case \"\(token)\" in")
            for (key,values) in families { print("      \(key)) choices='\(values.joined(separator:" "))';;") }
            print("    esac")
            print("  elif (( current == i + 2 )) && [[ \"\(verb)\" == set ]]; then")
            print("    case \"\(token)\" in \(editable)) choices='self';; esac\n  fi")
            print(zsh ? "  if [[ -n $choices ]]; then compadd -- $" + "{=choices}; else _files; fi" :
                    "  COMPREPLY=( $(compgen -W \"$choices\" -- \"$" + "{COMP_WORDS[COMP_CWORD]}\") )")
            print("}")
            print(zsh ? "compdef _nomoo_complete nomoo" : "complete -o default -F _nomoo_complete nomoo")
        default: throw AutomationError("Expected bash, zsh or fish.")
        }
    }
}

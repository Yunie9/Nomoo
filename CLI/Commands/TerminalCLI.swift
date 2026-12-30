import ArgumentParser
import Foundation
import NomooAutomation

extension CoreCLI {
    static let terminalUsage = """
    nomoo terminal read|screen|capture [--tab ID] [--tail N]
    nomoo terminal selection|status|size|cwd|process [--tab ID]
    nomoo terminal type|paste [--tab ID] (TEXT | --stdin) [--submit]
    nomoo terminal key [--tab ID] Enter Up Ctrl+C ...
    nomoo terminal submit|interrupt|eof [--tab ID]
    nomoo terminal spawn [--tab ID] [--title TITLE] [--cwd DIR] -- PROGRAM [ARG...]
    nomoo terminal wait [--tab ID] (--text TEXT | --regex RE | --change [--since REV] | --idle SECONDS | --exit) [--timeout SECONDS]
    Target the calling Tab or an explicit full Tab ID. --if-session ID pins the session.
    Input guards: --if-foreground ID, --if-screen-revision REV. Writes: --request-id ID.
    Input is dispatched to the terminal. Paste may run commands immediately.
    Output: --json | --field PATH | --quiet.
    """
    private struct TerminalOptions: ParsableArguments {
        @Argument var words: [String] = []
        @Option var tab: String?
        @Option var ifSession: String?
        @Option var ifForeground: String?
        @Option var ifScreenRevision: String?
        @Option(name:.customLong("request-id")) var requestID: String?
        @Option var title: String?
        @Option var cwd: String?
        @Option var tail: Int?
        @Flag var stdin = false
        @Flag var submit = false
        @Option var text: String?
        @Option var regex: String?
        @Flag var change = false
        @Option var since: String?
        @Option var idle: Double?
        @Flag(name:.customLong("exit")) var waitExit = false
        @Option var timeout: Double?
        @OptionGroup var common: CLIOptions
    }

    private static func readInput() throws -> String {
        var bytes = Data()
        let limit = 12 * 1024
        while let part = try FileHandle.standardInput.read(upToCount:limit + 1 - bytes.count), !part.isEmpty {
            bytes += part
            guard bytes.count <= limit else { throw AutomationError("Terminal input exceeds 12 KiB.") }
        }
        guard let text = String(data:bytes,encoding:.utf8) else { throw AutomationError("Expected UTF-8 text.") }
        return text
    }

    private static func findExecutable(_ command: String, directory: URL, path: String) throws -> String {
        let roots = command.contains("/") ? [""] : path.components(separatedBy:":")
        for root in roots {
            let base = root.isEmpty ? directory : URL(fileURLWithPath:root,isDirectory:true,relativeTo:directory)
            let url = URL(fileURLWithPath:command, relativeTo:base).absoluteURL
            if !command.isEmpty && FileManager.default.isExecutableFile(atPath:url.path) &&
                (try? url.resolvingSymlinksInPath().resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true {
                return url.path
            }
        }
        throw AutomationError("Program not found or not executable.")
    }

    static func terminal(_ args: [String]) throws {
        let separator = args.firstIndex(of:"--") ?? args.endIndex
        let flags = Array(args[..<separator])
        let opts = try TerminalOptions.parseCLI(flags)
        guard let action = opts.words.first, TerminalRequest.actions.contains(action) else { throw AutomationError(terminalUsage) }
        let outputOptions = opts.common
        let positional = Array(opts.words.dropFirst())
        let trailing = Array(args.dropFirst(separator + 1))
        let env = ProcessInfo.processInfo.environment
        var query = TerminalRequest(action, tab:opts.tab ?? "self")
        query.expectedSession = opts.ifSession
        query.foreground = opts.ifForeground
        query.revision = opts.ifScreenRevision
        query.requestID = opts.requestID
        query.tail = opts.tail
        query.submit = opts.submit
        query.source = env["NOMOO_TAB_ID"] ?? env["NOMOO_PANE_ID"]
        query.session = env["NOMOO_SESSION_ID"]
        query.instance = env["NOMOO_INSTANCE_ID"]
        let waiting = action == "wait"
        let conditions = [opts.text != nil,opts.regex != nil,opts.change,opts.idle != nil,opts.waitExit]
        guard conditions.filter({$0}).count == (waiting ? 1 : 0),
              opts.since == nil || opts.change, opts.timeout == nil || waiting,
              opts.idle.map({ $0 > 0 && $0.isFinite }) ?? true,
              opts.text?.isEmpty != true, opts.regex?.isEmpty != true,
              !opts.stdin || ["type","paste"].contains(action),
              opts.title == nil && opts.cwd == nil || action == "spawn" else { throw AutomationError(terminalUsage) }
        switch action {
        case "spawn":
            guard positional.isEmpty, opts.cwd?.isEmpty != true, let command = trailing.first else { throw AutomationError(terminalUsage) }
            let dir = URL(fileURLWithPath:opts.cwd ?? ".", isDirectory:true).absoluteURL
            query.title = opts.title
            query.cwd = dir.path
            query.executable = try findExecutable(command, directory:dir, path:env["PATH"] ?? "/usr/bin:/bin")
            query.arguments = trailing
        case "key": query.arguments = positional + trailing
        case "type","paste":
            let words = positional + trailing
            guard words.count == (opts.stdin ? 0 : 1) else { throw AutomationError(terminalUsage) }
            query.text = try opts.stdin ? readInput() : words[0]
        default:
            guard positional.isEmpty, trailing.isEmpty else { throw AutomationError(terminalUsage) }
            if waiting { query.action = opts.waitExit ? "status" : "capture" }
        }
        func call(_ q: TerminalRequest, deadline: DispatchTime = .distantFuture) throws -> [String:Any] {
            var request = AutomationRequest(action:.terminal)
            request.terminal = q
            guard let reply = try exchange(request, outputOptions, deadline: deadline) as? [String:Any] else {
                throw AutomationError("Invalid terminal response.")
            }
            return reply
        }
        // Resolve and pin the live process instance, including when the caller omitted guards.
        if TerminalRequest.inputs.contains(action) {
            try query.validate()
            var check = TerminalRequest("status",tab:query.tab)
            check.source = query.source
            check.session = query.session
            check.instance = query.instance
            check.expectedSession = query.expectedSession
            let state = try call(check)
            guard let session = state["sessionId"] as? String, let foreground = state["foregroundId"] as? String else {
                fail("CONFLICT","No verifiable foreground process.",opts.common.json)
            }
            query.expectedSession = query.expectedSession ?? session
            query.foreground = query.foreground ?? foreground
        }
        guard waiting else {
            let result = try call(query)
            let text: String
            switch action {
            case "spawn": text = result["tabId"] as? String ?? ""
            case "status": text = result["exited"] as? Bool == true ? "exited" : "running"
            case "cwd": text = result["cwd"] as? String ?? ""
            case "process": text = result["process"] as? String ?? ""
            case "size": text = "\(result["columns"] ?? "?")x\(result["rows"] ?? "?")"
            default: text = result["text"] as? String ?? ""
            }
            try output(result,outputOptions,text:text)
            return
        }
        let timeout = opts.timeout ?? 15
        guard timeout.isFinite, timeout > 0, timeout <= 3600 else { throw AutomationError("Expected timeout in (0,3600] seconds.") }
        let regex = try opts.regex.map { try NSRegularExpression(pattern:$0) }
        let deadline = DispatchTime.now() + timeout
        var stableSince: DispatchTime?
        var delay = 0.05
        var baseline = opts.since
        while DispatchTime.now() < deadline {
            let current = try call(query, deadline: deadline)
            let now = DispatchTime.now()
            guard now < deadline else { break }
            query.expectedSession = current["sessionId"] as? String
            let text = current["text"] as? String ?? ""
            let revision = current["screenRevision"] as? String
            if baseline == nil { baseline = revision }
            if opts.idle != nil && (stableSince == nil || baseline != revision) { stableSince = now; baseline = revision }
            if opts.text.map({text.contains($0)}) == true ||
                regex?.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) != nil ||
                (opts.change && revision != baseline) ||
                opts.idle.map({now >= (stableSince ?? now) + $0}) == true ||
                (opts.waitExit && current["exited"] as? Bool == true) {
                guard DispatchTime.now() < deadline else { break }
                try output(current,outputOptions,text:opts.waitExit ? "\(current["exitCode"] ?? "exited")" : text)
                return
            }
            let wake = min(DispatchTime.now() + delay, deadline)
            let clock = DispatchTime.now()
            if wake > clock {
                Thread.sleep(forTimeInterval: Double(wake.uptimeNanoseconds - clock.uptimeNanoseconds) / 1e9)
            }
            delay = min(0.5,delay*1.5)
        }
        fail("TIMEOUT","Terminal wait timed out.",opts.common.json)
    }

    // Ghostty macOS runs a command through login, whose exit status is unreliable.
    // Remain in the child's foreground group and wait for that one program only.
    static func terminalExec() {
        do {
            var info = stat()
            guard let path = getenv("NOMOO_LAUNCH_DIRECTORY").map({String(cString:$0)}),
                  path.hasPrefix("/"), isatty(STDIN_FILENO) == 1, lstat(path,&info) == 0,
                  info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 == 0o700
            else { exit(125) }
            unsetenv("NOMOO_LAUNCH_DIRECTORY")
            let folder = URL(fileURLWithPath:path,isDirectory:true)
            guard folder.lastPathComponent.hasPrefix("nomoo-launch-") else { exit(125) }
            let file = folder.appendingPathComponent("arguments")
            let q = try JSONDecoder().decode(TerminalRequest.self, from:Data(contentsOf:file))
            try q.validate()
            guard q.action == "spawn", let program = q.executable, let cwd = q.cwd, chdir(cwd) == 0 else { exit(125) }
            try FileManager.default.removeItem(at:file)
            let statusFile = folder.appendingPathComponent("result")
            func report(_ value: String) throws {
                try Data(value.utf8).write(to:statusFile, options:.withoutOverwriting)
            }
            let args = q.arguments.map { strdup($0) }
            guard args.allSatisfy({ $0 != nil }) else { exit(125) }
            // login(1) owns the initial group. Claim this new PTY before the child
            // can read from it, just as an interactive shell does at startup.
            if getpgrp() != getpid() {
                signal(SIGTTOU,SIG_IGN)
                guard setpgid(0,0) == 0, tcsetpgrp(STDIN_FILENO,getpgrp()) == 0 else { exit(125) }
                signal(SIGTTOU,SIG_DFL)
            }
            var pid: pid_t = 0
            let result = (args + [nil]).withUnsafeBufferPointer { argv in
                posix_spawn(&pid,program,nil,nil,UnsafeMutablePointer(mutating:argv.baseAddress!),environ)
            }
            args.forEach { free($0) }
            guard result == 0 else {
                try report("126")
                FileHandle.standardError.write(Data("Nomoo could not start the selected executable.\r\n".utf8))
                exit(126)
            }
            signal(SIGINT,SIG_IGN)
            signal(SIGQUIT,SIG_IGN)
            try? Data(String(pid).utf8).write(to:folder.appendingPathComponent("pid"),options:.withoutOverwriting)
            var status: Int32 = 0
            var child: pid_t
            repeat { child = waitpid(pid,&status,0) } while child < 0 && errno == EINTR
            guard child == pid else { exit(125) }
            let sig = status & 127
            let code = sig == 0 ? (status >> 8) & 255 : 128 + sig
            try report(String(code))
            exit(code)
        } catch { exit(125) }
    }
}

import ArgumentParser
import Foundation
import NomooAutomation

private struct LayoutOptions: ParsableArguments {
    @Argument var reference: String?
    @Option var pane: String?
    @Option var tab: String?
    @Option var desk: String?
    @Option var workspace: String?
    @Option var with: String?
    @Option var direction: String?
    @Option var ratio: Double?
    @Option var cwd: String?
    @Option var title: String?
    @OptionGroup var common: CLIOptions
}

extension CoreCLI {
    static let layoutUsage = """
    nomoo pane split [PANE | --pane ID | --tab ID] [--direction right|down|left|up] [--ratio N] [--title TITLE] [--cwd DIR]
    nomoo pane resize PANE --ratio N
    nomoo pane swap|merge PANE --with PANE
    nomoo tab move TAB (--pane PANE | --desk DESK)
    nomoo tab split TAB --pane PANE [--direction right|down|left|up] [--ratio N]
    nomoo layout export [--desk DESK] > layout.json
    nomoo layout check FILE | layout apply FILE [--workspace WORKSPACE]
    Layout edits keep focus. Ratio is the new pane's share (0.1–0.9), or the resized pane's share.
    Use - for stdin. Relative paths use the template's directory or --cwd.
    Tab types are terminal, file, files (file browser) and activity. Tool tabs start no shell.
    """

    static func layout(_ args: [String]) throws {
        guard args.count >= 2 else { throw AutomationError(layoutUsage) }
        let options = try LayoutOptions.parseCLI(Array(args.dropFirst(2)))
        let action = args.prefix(2).joined(separator:".")
        var request = LayoutRequest(action)
        let env = ProcessInfo.processInfo.environment
        request.source = env["NOMOO_TAB_ID"] ?? env["NOMOO_PANE_ID"]
        request.instance = env["NOMOO_INSTANCE_ID"]
        request.session = env["NOMOO_SESSION_ID"]
        request.title = options.title
        request.direction = options.direction
        request.ratio = options.ratio
        let bad = AutomationError(layoutUsage)
        guard options.with == nil || ["pane.merge","pane.swap"].contains(action),
              options.tab == nil || action == "pane.split",
              options.workspace == nil || action == "layout.apply",
              options.desk == nil || ["layout.export","tab.move"].contains(action),
              options.pane == nil || ["pane.split","tab.split","tab.move"].contains(action),
              options.cwd?.isEmpty != true else { throw bad }
        if let cwd = options.cwd { request.directory = URL(fileURLWithPath:cwd).standardizedFileURL.path }
        if let reference = options.reference { request.target = reference }
        switch action {
        case "pane.split":
            guard [options.pane,options.tab,options.reference].compactMap({ $0 }).count <= 1 else { throw bad }
            request.kind = options.tab == nil ? .pane : .tab
            request.target = options.tab ?? options.pane ?? request.target
        case "pane.swap", "pane.merge":
            request.destination = options.with
            request.destinationKind = .pane
        case "tab.move", "tab.split":
            guard options.reference != nil, (options.pane != nil) != (options.desk != nil) else { throw bad }
            request.kind = .tab
            request.destination = options.pane ?? options.desk
            request.destinationKind = options.pane == nil ? .desk : .pane
        case "layout.export":
            guard options.reference == nil || options.desk == nil else { throw bad }
            request.target = options.desk ?? request.target
            request.kind = .desk
        case "layout.check", "layout.apply":
            guard let path = options.reference, !path.isEmpty else { throw bad }
            request.kind = .workspace
            request.target = options.workspace ?? "self"
            let file = URL(fileURLWithPath:path).standardizedFileURL
            if request.directory == nil {
                request.directory = path == "-" ? FileManager.default.currentDirectoryPath : file.deletingLastPathComponent().path
            }
            let input = try path == "-" ? FileHandle.standardInput : FileHandle(forReadingFrom:file)
            defer { if input !== FileHandle.standardInput { try? input.close() } }
            var data = Data()
            while let part = try input.read(upToCount:16385 - data.count), !part.isEmpty {
                data.append(part)
                guard data.count <= 16384 else { throw AutomationError("Layout exceeds 16 KiB.") }
            }
            guard let text = String(data:data,encoding:.utf8) else { throw bad }
            request.template = text
        default: break
        }
        var envelope = AutomationRequest(action:.layout)
        envelope.layout = request
        let data = try exchange(envelope,options.common)
        let text: String
        if action == "layout.export" { text = try encode(data) }
        else if action == "layout.check" { text = "OK" }
        else { text = (data as? [String:Any])?["id"] as? String ?? "" }
        try output(data, options.common, text:text)
    }
}

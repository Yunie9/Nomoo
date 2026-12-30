import AppKit
import WebKit

// Run in a dedicated app. All files, terminal sessions and state are disposable.
@main @MainActor
private final class FileLifecycle: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = FileLifecycle()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await measure()
                exit(0)
            } catch {
                fputs("File sample failed: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    private func fixture(_ root: URL) throws -> WindowState {
        var spaces = [WorkspaceState]()
        for i in 0..<3 {
            var space = WorkspaceState(directory: root, name: "Files \(i)")
            space.desks.removeAll()
            for j in 0..<2 {
                let first = ContentTab(directory: root)
                var pane = PaneState(first)
                for k in 0..<8 {
                    let url = root.appendingPathComponent("text-\(i)-\(j)-\(k).txt")
                    let line = String(repeating: "x", count: 127) + "\n"
                    try String(repeating: line, count: 3072).write(to: url, atomically: true, encoding: .utf8)
                    pane.tabs.append(ContentTab(directory: root, file: url))
                }
                var desk = DeskState(pane: first)
                desk.layout = .terminal(pane)
                space.desks.append(desk)
            }
            space.selectedDesk = space.desks[0].id
            spaces.append(space)
        }
        var state = WindowState(workspace: spaces[0])
        state.workspaces = spaces
        return state
    }

    private func measure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nomoo-file-sample-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        guard let config = Bundle.main.url(forResource: "m0", withExtension: "ghostty"),
              let engine = TerminalEngine(configPath: config.path) else { throw CocoaError(.fileNoSuchFile) }
        let state = try fixture(root)
        let window = WorkspaceWindow(state: state, engine: engine, socketPath: nil,
                                     shellCommand: "/usr/bin/env -u HISTFILE /bin/zsh -f -i")
        defer { window.dispose() }
        window.show()
        let desks = state.workspaces.flatMap(\.desks)
        for desk in desks { precondition(window.focusDesk(desk.id)) }
        let files = desks.flatMap { $0.layout.contents.dropFirst() }
        let sessions = Set(window.terminalViews.compactMap(\.sessionID))
        precondition(sessions.count == 6)
        func count<T: NSView>(_ type: T.Type, _ view: NSView) -> Int {
            view.subviews.reduce(view is T ? 1 : 0) { $0 + count(type, $1) }
        }
        func report(_ stage: String) {
            let content = window.window.contentView!
            let mib = Double(HostSample().bytes!) / 1048576
            print("\(stage) host_mib=\(mib) panes=\(count(DocumentPane.self, content)) webviews=\(count(WKWebView.self, content))")
            fflush(stdout)
        }
        try await Task.sleep(for: .seconds(1))
        report("initial")
        var sync = [Double](), ready = [Double]()
        for file in files {
            let start = ProcessInfo.processInfo.systemUptime
            autoreleasepool { precondition(window.focusPane(file.id)) }
            sync.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
            var loaded = false
            for _ in 0..<500 {
                if let pane = window.focusedDocument, pane.fileURL == file.file, let web = pane.codeView {
                    let script = "globalThis.nomoo?.editor('\(pane.codeID)')?.getModel()?.getValueLength() === 393216"
                    if (try? await web.evaluateJavaScript(script)) as? Bool == true { loaded = true; break }
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            precondition(loaded, "Editor did not load \(file.label)")
            ready.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
        }
        for (name, values) in [("focus", sync), ("ready", ready)] {
            let sorted = values.sorted()
            print("\(name) n=\(values.count) median_ms=\(sorted[values.count/2]) p95_ms=\(sorted[Int(ceil(0.95 * Double(values.count))) - 1])")
        }
        try await Task.sleep(for: .seconds(1))
        report("visited")
        precondition(window.focusPane(desks[0].focus))
        try await Task.sleep(for: .seconds(22))
        report("idle")
        precondition(Set(window.terminalViews.compactMap(\.sessionID)) == sessions)
    }
}

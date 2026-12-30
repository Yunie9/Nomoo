import AppKit
import WebKit

/// Measures synchronous main-thread work, without waiting for frames between switches.
/// Run only as a dedicated, optimized test app. Every file and shell belongs to this sample.
@main @MainActor
private final class WorkspaceLifecycle: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = WorkspaceLifecycle()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let config = Bundle.main.url(forResource: "m0", withExtension: "ghostty"),
              let engine = TerminalEngine(configPath: config.path) else { exit(1) }
        DispatchQueue.main.async {
            do {
                try self.run(engine)
                exit(0)
            } catch {
                fputs("Workspace lifecycle sample failed: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    private func fixture(in root: URL) throws -> WindowState {
        var spaces: [WorkspaceState] = []
        for i in 0..<3 {
            var space = WorkspaceState(directory: root, name: "space\(i)")
            space.desks.removeAll()
            for j in 0..<3 {
                let first = ContentTab(directory: root)
                var pane = PaneState(first)
                pane.tabs.append(ContentTab(directory: root))
                for k in 0..<8 {
                    let file = root.appendingPathComponent("sample-\(i)-\(j)-\(k).swift")
                    try Data(repeating: UInt8(65 + k), count: 192 * 1024).write(to: file)
                    pane.tabs.append(ContentTab(directory: root, file: file))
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

    private func count<T: NSView>(_ type: T.Type, in view: NSView) -> Int {
        view.subviews.reduce(view is T ? 1 : 0) { $0 + count(type, in: $1) }
    }

    private func settle(_ seconds: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private func measure(_ name: String, count: Int, step: (Int) -> Void) {
        var times: [Double] = []
        for index in 0..<count {
            let start = ProcessInfo.processInfo.systemUptime
            autoreleasepool { step(index) }
            times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        times.sort()
        print("\(name) n=\(count) total_ms=\(times.reduce(0, +)) median_ms=\(times[count / 2])")
        fflush(stdout)
    }

    private func run(_ engine: TerminalEngine) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nomoo-lifecycle-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = try fixture(in: root)
        let window = WorkspaceWindow(state: state, engine: engine, socketPath: nil,
                                     shellCommand: "/usr/bin/env -u HISTFILE /bin/zsh -f -i")
        defer { window.dispose() }
        let desks = state.workspaces.flatMap(\.desks)
        let ids = desks.map { $0.layout.contents[0].id }
        let other = desks[8].layout.contents[1].id
        let center = ActivityCenter()
        center.testMode = true
        center.windows = { [weak window] in window.map { [$0] } ?? [] }

        autoreleasepool { window.show() }
        settle(0.6)
        measure("visit_remaining", count: 8) { precondition(window.focusDesk(desks[$0 + 1].id)) }
        settle(1)
        guard let host = HostSample().bytes, let content = window.window.contentView else {
            throw CocoaError(.fileReadUnknown)
        }
        let sessions = Set(window.terminalViews.compactMap(\.sessionID))
        precondition(sessions.count == 18)
        print("host_mib=\(Double(host) / 1048576) terminals=\(sessions.count) " +
              "documents=\(count(DocumentPane.self, in: content)) headers=\(count(TabHeader.self, in: content)) " +
              "webviews=\(count(WKWebView.self, in: content))")
        for id in ids {
            var notice = NoticeRequest("notify")
            notice.tab = id.uuidString
            notice.title = "Review"
            notice.kind = "waiting"
            precondition(center.perform(notice).success)
        }
        settle(0.35)
        measure("refresh", count: 50) { _ in center.refresh() }
        measure("tab", count: 60) { precondition(window.focusPane($0.isMultiple(of: 2) ? other : ids[8])) }
        settle(0.35)
        measure("desk", count: 36) { precondition(window.focusDesk(desks[$0 % desks.count].id)) }
        settle(0.5)
        precondition(Set(window.terminalViews.compactMap(\.sessionID)) == sessions)
        if let bytes = HostSample().bytes { print("final_mib=\(Double(bytes) / 1048576)") }
    }
}

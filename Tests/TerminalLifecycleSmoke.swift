import AppKit
import GhosttyKit

/// Real PTYs and the normal Ghostty event loop. No keyboard focus or user shell files required.
@main @MainActor
private enum TerminalLifecycleSmoke {
    private enum Failure: Error { case check(String) }

    static func main() {
        do { try run() }
        catch {
            fputs("FAIL terminal lifecycle: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func run() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nomoo-pty-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = #"""
        import os, signal, sys
        n = int(sys.argv[1])
        for i in range(500):
            sys.stdout.write('\033]2;step-%s-%s\007row-%s-%s\n' % (n, i, n, i))
        def resized(*args):
            os.write(1, ('SIZE-%s-%s\n' % (n, os.get_terminal_size().columns)).encode())
        signal.signal(signal.SIGWINCH, resized)
        print('\033]2;done-%s\007COMPLETE-%s' % (n,n), flush=True)
        input()
        print('INPUT-OK-%s' % n, flush=True)
        input()
        """#
        try script.write(to: root.appendingPathComponent("output.py"), atomically: true, encoding: .utf8)
        guard let config = Bundle.main.path(forResource: "m0", ofType: "ghostty"),
              let engine = TerminalEngine(configPath: config) else { throw Failure.check("startup") }
        let frame = NSRect(x: 0, y: 0, width: 740, height: 500)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let observed = NSHashTable<TerminalView>.weakObjects()
        var changes = 0
        for _ in 0..<2 {
            try autoreleasepool {
                var views: [TerminalView] = []
                defer {
                    for view in views {
                        view.close()
                        view.removeFromSuperview()
                    }
                }
                for i in 0..<5 {
                    let view = TerminalView(frame: frame)
                    window.contentView?.addSubview(view)
                    views.append(view)
                    observed.add(view)
                    view.titleChanged = { changes += 1 }
                    guard view.start(engine: engine, command: "/usr/bin/python3 -IS ./output.py \(i)", directory: root),
                          sized(view) else { throw Failure.check("initial surface") }
                    view.setPresented(false, focused: false)
                }
                try wait("hidden output") {
                    views.enumerated().allSatisfy { i, view in
                        #if !CMUX_GHOSTTYKIT
                        guard view.programTitle == "done-\(i)" else { return false }
                        #endif
                        return view.snapshot()?.contains("COMPLETE-\(i)") == true
                    }
                }
                for (i, view) in views.enumerated() {
                    let rows = view.snapshot()?.split(separator: "\n").filter { $0.hasPrefix("row-") }
                    guard rows?.map(String.init) == (0..<500).map({ "row-\(i)-\($0)" }) else {
                        throw Failure.check("hidden scrollback")
                    }
                }
                for step in 0..<15 {
                    for view in views {
                        view.setFrameSize(NSSize(width: 650 + step, height: 480))
                        view.layoutSubtreeIfNeeded()
                    }
                }
                // The surface reports the new width before Ghostty sends SIGWINCH.
                // Wait for the child itself to observe that final width.
                try wait("hidden PTY resize") {
                    views.enumerated().allSatisfy { i, view in
                        guard sized(view), let surface = view.surface else { return false }
                        let columns = ghostty_surface_size(surface).columns
                        return view.snapshot()?.contains("SIZE-\(i)-\(columns)") == true
                    }
                }
                for view in views { view.submit() }
                try wait("hidden PTY input") {
                    views.enumerated().allSatisfy { i, view in
                        view.snapshot()?.contains("INPUT-OK-\(i)") == true
                    }
                }

                for view in views {
                    view.setFrameSize(NSSize(width: 630, height: 480))
                    view.layoutSubtreeIfNeeded()
                    view.setPresented(true, focused: false)
                    guard sized(view) else { throw Failure.check("revealing a pending resize") }
                    view.setFrameSize(NSSize(width: 610, height: 480))
                    view.layoutSubtreeIfNeeded()
                    guard sized(view) else { throw Failure.check("visible TUI resize") }
                    view.setPresented(false, focused: false)
                    view.setFrameSize(frame.size)
                    view.layoutSubtreeIfNeeded()
                    view.enqueueTitle("stale", directory: false)
                }
            }
            let closed = changes
            try wait("terminal release") { observed.allObjects.isEmpty }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
            guard changes == closed else { throw Failure.check("title delivered after close") }
        }
        print("PASS terminal lifecycle: hidden output, PTY resize, input, title delivery and view release")
    }

    private static func sized(_ view: TerminalView) -> Bool {
        guard let surface = view.surface else { return false }
        let size = ghostty_surface_size(surface)
        let expected = view.convertToBacking(view.bounds).size
        return size.width_px == UInt32(expected.width) && size.height_px == UInt32(expected.height)
    }

    private static func wait(_ message: String, until ready: () -> Bool) throws {
        let deadline = Date(timeIntervalSinceNow: 8)
        while !ready() {
            guard Date() < deadline else { throw Failure.check(message) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
        }
    }
}

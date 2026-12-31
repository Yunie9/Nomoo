import AppKit
import WebKit

// Run against the packaged editor code. Count messages at the WebKit boundary,
// never by adding counters to the shipping application.
@main @MainActor
private enum MonacoLifecycleSmoke {
    struct Failure: Error { let reason: String }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                print("PASS Monaco shared surface, layout updates, drafts, undo, eviction and release")
                exit(0)
            } catch {
                fputs("FAIL \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 460),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).swift")
        try "first\nsecond\nthird".write(to: file, atomically: true, encoding: .utf8)
        defer { window.close(); try? FileManager.default.removeItem(at: file) }

        let container = window.contentView!
        let host = MonacoHost(container: container)
        func add(_ x: CGFloat) throws -> DocumentPane {
            let pane = DocumentPane(document: try FileDocument(url: file),
                frame: NSRect(x: x, y: 0, width: 480, height: 460), host: host, isMarkdown: false, line: nil)
            container.addSubview(pane)
            pane.setPresented(true)
            return pane
        }
        func check(_ ok: Bool, _ reason: String) throws {
            if !ok { throw Failure(reason: reason) }
        }
        func waitFor(_ script: String) async throws {
            for _ in 0..<150 {
                if try await host.web?.evaluateJavaScript(script) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            throw Failure(reason: script)
        }
        func countUpdates() async throws -> Int {
            _ = try await host.web?.evaluateJavaScript("window.updates=0")
            for _ in 0..<12 {
                host.schedule()
                try await Task.sleep(for: .milliseconds(16))
            }
            return try await host.web?.evaluateJavaScript("window.updates") as? Int ?? -1
        }
        let a = try add(0), b = try add(480)
        let released = { [weak initial = host.web] in initial == nil }
        let left = "nomoo.editor('\(a.codeID)')", right = "nomoo.editor('\(b.codeID)')"
        try check(a.codeView === b.codeView && !released(), "split created multiple surfaces")
        try await waitFor("!!globalThis.nomoo && !!\(left) && !!\(right)")
        _ = try await host.web?.evaluateJavaScript("""
            window.updates=0; window.configures=0;
            const update=nomoo.update, configure=nomoo.configure;
            nomoo.update=(...args)=>{window.updates++;return update(...args)};
            nomoo.configure=(...args)=>{window.configures++;return configure(...args)};
            true
            """)
        // Two documents share a bridge. A close review needs exactly one
        // acknowledgement and must not pull either full model into Swift.
        _ = try await host.web?.evaluateJavaScript("""
            window.checks=0;window.copies=0;
            const bridge=window.webkit.messageHandlers.code, send=bridge.postMessage.bind(bridge);
            bridge.postMessage=data=>{
                if (!data.id) window.checks++
                if (window.badRange && data.changes) {
                    window.badRange=false
                    data.changes[0][0]=1000000
                }
                return send(data)
            };
            const flush=nomoo.flush;
            nomoo.flush=id=>{window.copies++;return flush(id)};
            true
            """)
        func drain() async -> Bool {
            await withCheckedContinuation { continuation in
                FileEditorInput.drain([a, b]) { continuation.resume(returning: $0) }
            }
        }
        let synced = await drain()
        try check(synced, "shared bridge did not acknowledge")
        try await waitFor("window.checks===1 && window.copies===0")
        _ = try await host.web?.evaluateJavaScript("dispatchEvent(new CompositionEvent('compositionstart'))")
        let composing = await drain()
        try check(!composing, "unfinished composition allowed a close")
        _ = try await host.web?.evaluateJavaScript("dispatchEvent(new CompositionEvent('compositionend'))")
        let finished = await drain()
        try check(finished, "composition end did not allow another review")
        print("PASS one shared acknowledgement, no full model copies, composition guard")
        _ = try await host.web?.evaluateJavaScript("""
            window.badRange=true;
            \(right).trigger('keyboard','type',{text:'恢复 '});
            \(right).trigger('keyboard','type',{text:'✨ '});
            true
            """)
        try await waitFor("window.copies===1")
        let recovered = await drain()
        try check(recovered && b.draft == "恢复 ✨ first\nsecond\nthird", "invalid range recovery lost a following edit")
        print("PASS invalid delta recovered in bridge order")
        let visibleUpdates = try await countUpdates()
        a.contentStyle.size = 18
        a.setFrameSize(NSSize(width: 400, height: 460))
        a.showSource(line: 2)
        try await waitFor("\(left).getSelection().startLineNumber===2 && \(left).getRawOptions().fontSize===18 && \(left).getLayoutInfo().width===400")
        a.showSource(line: 3)
        try await waitFor("\(left).getSelection().startLineNumber===3")
        _ = try await host.web?.evaluateJavaScript("\(left).trigger('keyboard','type',{text:'中文'})")
        try await waitFor("\(left).getValue().includes('中文')")
        try check(a.draft.contains("中文"), "native draft did not receive edits")
        a.setPresented(false)
        b.setPresented(false)
        try await waitFor("!\(left) && !\(right)")
        MonacoHost.configure(EditorPreferences())
        let hiddenUpdates = try await countUpdates()
        let hiddenConfigures = try await host.web?.evaluateJavaScript("window.configures") as? Int
        print("12 unchanged callbacks, updates visible=\(visibleUpdates) hidden=\(hiddenUpdates) hidden_configures=\(hiddenConfigures ?? -1)")
        a.setPresented(true)
        try await waitFor("!!\(left) && \(left).getValue().includes('中文') && window.configures===1")
        _ = try await host.web?.evaluateJavaScript("\(left).trigger('keyboard','undo',null)")
        try await waitFor("\(left).getValue().includes('third')")
        _ = try await host.web?.evaluateJavaScript("\(left).trigger('keyboard','redo',null)")
        try await waitFor("\(left).getValue().includes('中文')")
        a.setPresented(false)
        var others = [DocumentPane]()
        for _ in 0..<16 {
            let pane = try add(0)
            try await waitFor("!!nomoo.editor('\(pane.codeID)')")
            pane.setPresented(false)
            others.append(pane)
        }
        try await waitFor("nomoo.flush('\(a.codeID)')===null && nomoo.flush('\(b.codeID)')===null")
        let retained = others.map { "nomoo.flush('\($0.codeID)')!==null" }
        try await waitFor(retained.joined(separator: " && "))
        try check(a.draft.contains("中文"), "eviction lost the draft")
        a.setPresented(true)
        try await waitFor("!!\(left) && \(left).getValue().includes('中文')")
        // Simulate WebKit notifying the host after the last edit was acknowledged.
        let acknowledged = await drain()
        try check(acknowledged, "draft not acknowledged before restart")
        let expected = a.draft
        if let view = host.web { host.webViewWebContentProcessDidTerminate(view) }
        try await waitFor("!!globalThis.nomoo && !!\(left)")
        let restored = try await host.web?.evaluateJavaScript("\(left).getValue()") as? String
        try check(restored == expected && a.dirty, "restart lost acknowledged edits")
        print("PASS WebKit termination callback restores dirty model")
        if CommandLine.arguments.contains("--idle") {
            // Reject only the first idle acknowledgement, as during a transient bridge failure.
            _ = try await host.web?.evaluateJavaScript("""
                const handler = window.webkit.messageHandlers.code, original = handler.postMessage.bind(handler)
                handler.postMessage = data => {
                    if (data.id) return original(data)
                    handler.postMessage = original
                    return Promise.reject(Error("temporary failure"))
                }
                true
                """)
            let idleReleased = { [weak view = host.web] in view == nil }
            a.setPresented(false)
            try await waitFor("!\(left)")
            for _ in 0..<500 where !idleReleased() { try await Task.sleep(for: .milliseconds(50)) }
            try check(idleReleased() && host.web == nil, "idle timer did not release WKWebView")
            a.setPresented(true)
            try await waitFor("!!globalThis.nomoo && !!\(left) && \(left).getValue().includes('中文')")
            print("PASS 20 s idle release and reload with dirty draft")
        }
        let lastReleased = { [weak last = host.web] in last == nil }
        for pane in others + [b, a] { pane.closeDocument(); pane.removeFromSuperview() }
        for _ in 0..<80 where !lastReleased() { try await Task.sleep(for: .milliseconds(25)) }
        try check(host.web == nil && lastReleased(), "surface retained after last document closed")
        try check(visibleUpdates == 0 && hiddenUpdates == 0 && hiddenConfigures == 0, "redundant WebKit work")
    }
}

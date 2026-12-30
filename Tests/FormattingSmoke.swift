import AppKit
import WebKit

@main @MainActor final class FormattingSmoke: NSObject, NSApplicationDelegate {
    static var owner: FormattingSmoke?
    static func main() {
        if CommandLine.arguments.contains("--slow") {
            Thread.sleep(forTimeInterval:0.3)
            let text = FileHandle.standardInput.readDataToEndOfFile()
            FileHandle.standardOutput.write(Data(String(decoding:text,as:UTF8.self).uppercased().utf8))
            exit(0)
        }
        let app = NSApplication.shared
        owner = FormattingSmoke()
        app.delegate = owner
        app.run()
    }
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:540),styleMask:.titled,backing:.buffered,defer:false)
    lazy var host = MonacoHost(container:window.contentView!)
    let dir = Bundle.main.bundleURL
    func applicationDidFinishLaunching(_ notification: Notification) {
        window.orderFront(nil)
        Task {
            do { try await run(); exit(0) }
            catch { print("FAIL",error,(error as NSError).userInfo);exit(1) }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+45) { exit(2) }
    }
    enum Problem: Error { case check(String) }
    func check(_ condition: Bool,_ message:String) throws {
        if !condition { throw Problem.check(message) }
    }
    func eval(_ pane:DocumentPane,_ expr:String) async throws -> Bool {
        let script = "const id=tab,e=globalThis.nomoo?.editor(id);if(!e?.getModel())return false;"+expr
        return try await withCheckedThrowingContinuation { reply in
            host.web!.callAsyncJavaScript(script,arguments:["tab":pane.codeID],in:nil,in:.page) { result in
                reply.resume(with:result.map { $0 as? Bool == true })
            }
        }
    }
    func wait(_ pane:DocumentPane,_ condition:String) async throws {
        for _ in 0..<120 {
            if try await eval(pane,"return "+condition) { return }
            try await Task.sleep(nanoseconds:30_000_000)
        }
        throw Problem.check(condition)
    }
    func open(_ ext:String,_ text:String) async throws -> DocumentPane {
        let file=dir.appendingPathComponent("test space."+ext)
        try text.write(to:file,atomically:true,encoding:.utf8)
        let pane=DocumentPane(document:try FileDocument(url:file),frame:window.contentView!.bounds,
                              host:host,isMarkdown:false,line:nil)
        window.contentView!.addSubview(pane)
        pane.setPresented(true)
        if !pane.editing { pane.editButton.performClick(nil) }
        try await wait(pane,"!e.getRawOptions().readOnly && !!e.getAction('nomoo.format')")
        return pane
    }
    func run() async throws {
        var config=EditorPreferences(["editor.tabSize":2,"editor.detectIndentation":false])
        try config.setFormatters(["txt = /usr/bin/tr a-z A-Z","bad = /usr/bin/false",
                                  "slow = \"\(Bundle.main.executablePath!)\" --slow","go = gofmt"])
        MonacoHost.configure(config)
        for (ext,text) in [("json","{\"word\":\"中🌿\",\"n\":1}"),("html","<section><div>a</div><div>b</div></section>"),
                           ("css","a{color:red;}"),("scss","a{color:red;}"),("less","a{color:red;}"),
                           ("go","package main\nfunc main(){println(1)}\n")] {
            if ext == "go", ProcessInfo.processInfo.environment["NOMOO_TEST_GOFMT"] == nil {
                print("SKIP gofmt unavailable")
                continue
            }
            let pane=try await open(ext,text)
            try check(try await eval(pane,"await e.getAction('nomoo.format').run();return e.getValue().includes('\\n')"),"format \(ext)")
            try check(pane.draft != text && pane.dirty,"native edit \(ext)")
            try check(try String(contentsOf:pane.fileURL,encoding:.utf8)==text,"file changed")
            try check(try await eval(pane,"await e.getModel().undo();return true"),"undo")
            try check(pane.draft==text && !pane.dirty,"undo draft \(ext)")
            if ext=="json" {
                try check(try await eval(pane,"e.setValue('before {\"a\":1} after');e.setSelection({startLineNumber:1,startColumn:8,endLineNumber:1,endColumn:15});return await nomoo.format(id)"),"range")
                try check(pane.draft=="before {\n  \"a\": 1\n} after","selection \(pane.draft)")
            }
            print("PASS",ext)
            pane.closeDocument()
            pane.removeFromSuperview()
        }
        let pane=try await open("txt","keep abc 🌿")
        try check(try await eval(pane,"e.setSelection({startLineNumber:1,startColumn:6,endLineNumber:1,endColumn:9});return await nomoo.format(id)"),"selection")
        try check(pane.draft=="keep ABC 🌿","selection result \(pane.draft)")
        pane.closeDocument()
        for ext in ["bad","unknown","slow"] {
            let file=try await open(ext,"abc")
            let test=ext=="slow" ? "const pending=nomoo.format(id);e.setValue('new');return !(await pending)" : "return !(await nomoo.format(id))"
            try check(try await eval(file,test),"failure handling \(ext)")
            try check(file.draft==(ext=="slow" ? "new":"abc"),"draft \(file.draft)")
            file.closeDocument()
        }
        let file=dir.appendingPathComponent("test.txt")
        let large=String(repeating:"abcd",count:100000)
        let echo=try await Task.detached {try FileFormatter.run(["/bin/cat"],file:file,input:large)}.value
        try check(echo==large,"large stdin")
        do {
            _ = try await Task.detached {try FileFormatter.run(["/bin/sleep","2"],file:file,input:"abc",timeout:0.1)}.value
            throw Problem.check("timeout missing")
        } catch FileFormatter.Failure.timeout {}
        print("PASS selection isolation, error, stale draft, large pipes, timeout")
    }
}

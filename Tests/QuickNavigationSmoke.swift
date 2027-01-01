import AppKit

@main
struct QuickNavigationSmoke {
    @MainActor static func main() {
        let app = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),
                              styleMask:[.titled],backing:.buffered,defer:false)
        window.orderFront(nil)
        var gesture = ShiftGesture()
        func shift(_ time:Double, _ flags:NSEvent.ModifierFlags, _ code:UInt16 = 56) -> Bool {
            gesture.handle(NSEvent.keyEvent(with:.flagsChanged, location:.zero, modifierFlags:flags,
                timestamp:time, windowNumber:0, context:nil, characters:"", charactersIgnoringModifiers:"",
                isARepeat:false, keyCode:code)!)
        }
        precondition(!shift(1,.shift) && !shift(1.1,[]) && !shift(1.2,.shift) && shift(1.3,[]))
        precondition(!shift(2,.shift) && !shift(2.1,[.shift,.command],55) && !shift(2.2,[]))
        precondition(!shift(2.3,.shift) && !shift(2.4,[]))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("nav-\(UUID())")
        let folder = root.appendingPathComponent("sub")
        let file = folder.appendingPathComponent("Sample.swift")
        try! fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try! fm.createDirectory(at:root.appendingPathComponent(".git"),withIntermediateDirectories:true)
        try! "test".write(to:file,atomically:true,encoding:.utf8)
        try! fm.createDirectory(at:root.appendingPathComponent("node_modules"),withIntermediateDirectories:true)
        try! "test".write(to:root.appendingPathComponent("node_modules/Sample.swift"),atomically:true,encoding:.utf8)
        precondition(FileSearchModel.projectRoot(folder).path == root.path)
        func resolve(_ paths: [String], fixed: String? = nil) -> WorkspaceRootResolution {
            WorkspaceRootResolver.inspect(fixed:fixed,terminals:paths,files:[folder.path])
        }
        let auto = resolve([folder.path,root.path])
        precondition(auto == resolve([root.path,folder.path,folder.path]))
        precondition(auto.root == root.path && auto.reason == "shared_project_root")
        precondition(resolve([]).source == "files")
        precondition(resolve([folder.path],fixed:"/manual").root == "/manual")
        precondition(resolve([NSHomeDirectory()]).reason == "too_broad")
        let sibling = root.appendingPathComponent("sub2")
        for project in [folder,sibling] {
            try! fm.createDirectory(at:project.appendingPathComponent(".git"),withIntermediateDirectories:true)
        }
        precondition(resolve([folder.path,sibling.path]).root == root.path)
        precondition(resolve([folder.path,sibling.path]).reason == "common_ancestor")
        try! fm.removeItem(at:folder.appendingPathComponent(".git"))
        let token = FileReference.selectedReference("│ `src/.../sub/  │\n│ Sample.swift#L138` │")
        precondition(token == "src/.../sub/Sample.swift#L138")
        precondition(FileReference.isPartialPath(token!))
        precondition(!FileReference.isPartialPath("https://example.com/test.md"))
        precondition(!FileReference.isPartialPath("3.14"))
        for path in ["../asdasda.html", "asdasda.html", "notes.md", "文件名.swift#L138", "test.spec.ts:42"] {
            let line = "$ " + path
            for cell in 2..<line.utf16.count {
                precondition(ReferenceFinder.searchHit(in: line, at: cell)?.text == path, line)
            }
        }
        let wrapped = "src/sub/Sample.swift#L138"
        for cell in [0, 6, 12, 19] {
            precondition(ReferenceFinder.searchHit(in: wrapped, at: cell, spanning: [4, 11, 17])?.text == wrapped)
        }
        for text in ["3.14", "127.0.0.1", "x@y.com", "https://host/path.md", "normal"] {
            precondition(ReferenceFinder.searchHit(in: text, at: 0) == nil)
        }
        let panel = FileSearchModel(recent:[],root:folder,reference:token)
        panel.configureScope(fixed:sibling.path,terminals:[folder.path,sibling.path],files:[])
        precondition(panel.line == nil)
        var results = [URL]()
        panel.browse { _, urls, _ in results = urls ?? [] }
        @MainActor func finishSearch(_ url:URL?) {
            panel.stop()
            precondition(url?.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path, "unexpected URL \(String(describing:url)) for \(file)")
            try! fm.removeItem(at:root)
            let commands = CommandPicker(items:[
                .init(id:"newTab", title:"新建标签", section:"工作台", shortcut:"⌘T"),
                .init(id:"splitRight", title:"向右分屏", section:"工作台", shortcut:"⌘D")
            ])
            commands.show(in:window) { choice in
                precondition(choice == "splitRight")
                print("PASS Shift taps, project search, command filtering, shortcut hints and Enter")
                exit(0)
            }
            Task { @MainActor in
                let (field, table) = search("工作台 split")
                precondition(table.numberOfRows == 1)
                precondition(table.view(atColumn:0, row:0, makeIfNecessary:true)?.toolTip?.contains("⌘D") == true)
                enter(field)
            }
        }
        @MainActor func search(_ query:String) -> (NSSearchField, NSTableView) {
            let content = window.attachedSheet!.contentView!
            let field = content.subviews.compactMap { $0 as? NSSearchField }.first!
            let table = content.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
            field.stringValue = query
            field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field))
            return (field,table)
        }
        @MainActor func enter(_ field: NSSearchField) {
            precondition(field.delegate?.control?(field,textView:NSTextView(),doCommandBy:#selector(NSResponder.insertNewline(_:))) == true)
        }
        Task { @MainActor in
            precondition(panel.line == 138)
            let field = panel.searchField
            field.stringValue = "sub sam"
            panel.refreshResults()
            precondition(panel.line == nil)
            for _ in 0..<100 where results.isEmpty { try? await Task.sleep(nanoseconds:20_000_000) }
            precondition(results.count == 1)
            field.stringValue = "no-such-file-here"
            panel.refreshResults()
            precondition(results.isEmpty)
            field.stringValue = "Sample.swift:42"
            panel.navigate(sibling)
            precondition(panel.line == 42 && results.isEmpty)
            panel.parentDirectory()
            for _ in 0..<100 where results.isEmpty { try? await Task.sleep(nanoseconds:20_000_000) }
            precondition(results.count == 1 && panel.line == 42)
            try! "other".write(to:sibling.appendingPathComponent("Sample.swift"),atomically:true,encoding:.utf8)
            panel.expandSearch()
            for _ in 0..<100 where results.count != 2 { try? await Task.sleep(nanoseconds:20_000_000) }
            precondition(results.count == 2 && panel.allProjects)
            let selected = results.first { $0.path.hasSuffix("/sub/Sample.swift") }
            field.stringValue = root.deletingLastPathComponent().lastPathComponent + "/" + root.lastPathComponent
            panel.refreshResults()
            precondition(results.isEmpty, "an ancestor outside the projects matched all files")
            field.stringValue = file.path
            panel.refreshResults()
            precondition(results.count == 1 && results.first?.path == file.path, "absolute path in project search")
            field.stringValue = "sub2/Sample.swift"
            panel.refreshResults()
            precondition(results.count == 1 && results[0].path.hasSuffix("/sub2/Sample.swift"))
            finishSearch(selected)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+6) { exit(1) }
        app.run()
    }
}

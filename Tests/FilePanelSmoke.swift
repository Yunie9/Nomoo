import AppKit
import WebKit

private struct CheckFailure: LocalizedError {
    let errorDescription: String?

    init(_ description: String) { errorDescription = description }
}

@MainActor
private final class FilePanelSmoke: NSObject, NSApplicationDelegate {
    private let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 540),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let terminal = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 540))
    private let secondTerminal = NSTextView(frame: NSRect(x: 400, y: 0, width: 360, height: 540))
    // A real mouse press in an unrelated app must not dismiss this fixture.
    private let controller = FileToolsController(includeOtherApps: false)

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await run()
                print("PASS: file panel shortcuts, pending input on switch and close, save, hidden preview release, Markdown source fidelity, draft on hide and jump, static HTML, conflict recovery, dirty cancel/discard and focus restore")
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
    }

    private func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("nomoo-file-panel-\(UUID())", isDirectory: true)
        let child = root.appendingPathComponent("Nested", isDirectory: true)
        try files.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try Data("child".utf8).write(to: child.appendingPathComponent("lazy.txt"))
        let source = root.appendingPathComponent("test file.txt")
        try Data("first\r\nsecond\r\nthird".utf8).write(to: source)

        // No yield between browse and navigate. A fast user choice must not
        // cancel scope discovery, or get reset when discovery finishes.
        let early = FileSearchModel(recent: [], root: root, exactRoot: true)
        early.configureScope(fixed: root.path, terminals: [root.path], files: [])
        early.browse { _, _, _ in }
        early.navigate(child)
        try await waitUntil("scope resolution survives early navigation") { !early.projects.isEmpty }
        try check(early.activeRoot == child.standardizedFileURL, "scope resolution leaves the selected directory intact")
        early.stop()

        parent.title = "Nomoo File Panel Fixture"
        let content = NSView()
        content.addSubview(terminal)
        content.addSubview(secondTerminal)
        parent.contentView = content
        parent.makeKeyAndOrderFront(nil)
        parent.makeFirstResponder(terminal)
        let picker = FileSearchModel(recent:[],root:root,exactRoot:true,reference:"lazy.txt:1")
        picker.configureScope(fixed:root.path,terminals:[],files:[])
        var chosen: (URL,Int?)?
        controller.showTree(root:root,in:parent,picker:picker,focusSearch:true) { url,line,_ in chosen = (url,line) }
        let filesPanel = try require(parent.childWindows?.first,"Files")
        let results = try require(views(FileOutline.self,in:filesPanel.contentView).first,"results")
        try await waitUntil("automatic search") { results.selectedFile?.lastPathComponent == "lazy.txt" }
        try await waitUntil("read-only preview") {
            self.views(DocumentPane.self,in:filesPanel.contentView).contains { !$0.editing && $0.draft == "child" }
        }
        let previewSwitch = try require(views(NSButton.self,in:filesPanel.contentView).first { $0.toolTip == localized("Show Preview") }, "preview switch")
        let selectedBeforeLanguageChange = results.selectedFile
        let query = picker.searchField.stringValue
        let originalLanguage = AppLanguage.current
        AppLanguage.current = .chinese
        controller.refreshLanguage()
        try check(previewSwitch.toolTip == localized("Show Preview") &&
                  picker.scopeButton.accessibilityLabel() == localized("Search Scope") &&
                  picker.searchField.placeholderString == localized("Quick Open File") &&
                  picker.searchField.stringValue == query && results.selectedFile == selectedBeforeLanguageChange,
                  "changing language updates file controls without losing the search or selection")
        AppLanguage.current = originalLanguage
        controller.refreshLanguage()
        previewSwitch.performClick(nil)
        try check(views(DocumentPane.self,in:filesPanel.contentView).isEmpty,"hiding preview releases document")
        previewSwitch.performClick(nil)
        try await waitUntil("restore preview") { !self.views(DocumentPane.self,in:filesPanel.contentView).isEmpty }
        try check(press(filesPanel,"j",38,[.command,.option]),"reveal selected result")
        try await waitUntil("expanded file location") {
            !results.showingResults && results.selectedFile?.lastPathComponent == "lazy.txt"
        }
        try check(press(filesPanel,"r",15,.command),"refresh")
        picker.searchField.stringValue = ""
        picker.refreshResults()
        try await waitUntil("return to tree") { !results.showingResults && results.numberOfRows == 2 }
        results.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
        try check(press(filesPanel,"\u{f701}",125,.command),"enter folder")
        try await waitUntil("navigate down") { results.root.lastPathComponent == "Nested" && results.hasItems }
        try check(press(filesPanel,"\u{f700}",126,.command),"parent folder")
        try await waitUntil("navigate up") { results.root.lastPathComponent == root.lastPathComponent && results.hasItems }
        picker.searchField.stringValue = "test file.txt:2"
        picker.refreshResults()
        try await waitUntil("match after refresh") { results.selectedFile?.lastPathComponent == "test file.txt" }
        results.openSelected()
        try check(chosen?.0.lastPathComponent == source.lastPathComponent && chosen?.1 == 2 && !controller.isVisible,"immediate open with line")
        let recent = FileSearchModel(recent:[source],root:nil)
        var externalReturn = false
        controller.showTree(root:root,in:parent,picker:recent,focusSearch:true) { url,_,external in
            externalReturn = external && url.path == source.path
        }
        let recentWindow = try require(parent.childWindows?.first,"recent window")
        try check(press(recentWindow,"\r",36,.command) && externalReturn,"Command Return external handoff")
        controller.showTree(root: root, in: parent) { url, line, _ in chosen = (url, line) }
        let panel = try require(parent.childWindows?.first, "file panel attached")
        let jump = try require(views(NSButton.self, in: panel.contentView).first { $0.title == localized("Go to Line") }, "jump button")
        try check(jump.toolTip == jump.title + " (⌘L)", "line shortcut visible")
        try check(!controller.canHandleShortcut("save") && !controller.canHandleShortcut("panelLine"), "empty tree has no document commands")
        let outline = try require(views(NSOutlineView.self, in: panel.contentView).first, "native file tree installed")
        try await waitUntil("first-level listing") { outline.numberOfRows == 2 }
        try check(!outline.isItemExpanded(try require(outline.item(atRow: 0), "directory row")), "folder starts collapsed")
        outline.expandItem(outline.item(atRow: 0))
        try await waitUntil("expanded child listing") {
            outline.numberOfRows == 3 && self.views(NSTextField.self, in: outline.view(atColumn: 0, row: 1, makeIfNecessary: true))
                .contains { $0.stringValue == "lazy.txt" }
        }

        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try await waitUntil("selection loads latest file in shared editor") {
            self.views(DocumentPane.self, in: panel.contentView).contains { $0.draft == "child" && $0.codeView != nil }
        }
        try check(panel.firstResponder === outline && !controller.hasUnsavedEdits, "preview preserves tree focus")
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try check(views(DocumentPane.self, in: panel.contentView).isEmpty, "directory clears preview")
        try check(controller.showFile(source, line: 2, in: parent), "opens the specified line")
        try await waitUntil("Monaco document installed") { !self.views(DocumentPane.self, in: panel.contentView).isEmpty }
        let pane = try require(views(DocumentPane.self, in: panel.contentView).first, "Monaco document installed")
        try check(controller.canHandleShortcut("save") && controller.canHandleShortcut("panelLine") &&
                  !controller.canHandleShortcut("outline") && !controller.canHandleShortcut("preview"), "text document command availability")
        let web = try require(pane.codeView, "Monaco loaded")
        let editor = "nomoo.editor('\(pane.codeID)')"
        try await waitUntil("selected requested line") { pane.codeLine == 2 }
        let selected = try await web.evaluateJavaScript("\(editor).getSelection().startLineNumber")
        try check(pane.editing && selected as? Int == 2, "text opens editable at requested line")

        func press(_ window:NSWindow, _ key:String, _ code:UInt16, _ flags:NSEvent.ModifierFlags) -> Bool {
            let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
            return window.performKeyEquivalent(with:event)
        }
        panel.layoutIfNeeded()
        try check(pane.editButton.image != nil, "wide editor toolbar exposes shortcut")
        let opener = try require(views(FileOpenControl.self, in:pane).first, "external opener")
        let buttons = views(NSButton.self, in:opener)
        let primary = try require(buttons.first { $0.toolTip?.hasSuffix(" (⌥⌘O)") == true }, "open in app shortcut")
        try check(buttons.contains { $0.toolTip == localized("Open With…") + " (⌥⇧⌘O)" }, "application menu shortcut")
        // Use only this process's settings. A stale lookup must not replace
        // the application chosen while the previous icon was still loading.
        let previousApps = ExternalFileOpen.savedApps
        let previewApp = "/System/Applications/Preview.app"
        let textEdit = "/System/Applications/TextEdit.app"
        ExternalFileOpen.savedApps = ["openWith.ext.txt": previewApp]
        ExternalFileOpen.savedApps = ["openWith.ext.txt": textEdit]
        try check(primary.accessibilityLabel() == localized("Open With…"), "icon lookup is deferred")
        let label = localized("Open with %@", files.displayName(atPath: textEdit))
        try await waitUntil("preferred application and icon") {
            primary.accessibilityLabel() == label && primary.image?.size == NSSize(width: 20, height: 20)
        }
        let icon = primary.image
        opener.refreshLanguage()
        try check(primary.image === icon, "language refresh reuses the icon")
        ExternalFileOpen.savedApps = previousApps
        try check(press(panel, "e", 14, [.control,.command]), "finish editing shortcut")
        try await waitUntil("edit hint follows mode") {
            !pane.editing && pane.editButton.toolTip == localized("Edit") + " (⌃⌘E)"
        }
        func waitForReadOnly(_ expected:Bool) async throws {
            for _ in 0..<60 {
                if try await web.evaluateJavaScript("\(editor).getRawOptions().readOnly") as? Bool == expected { return }
                try await Task.sleep(for:.milliseconds(50))
            }
            throw CheckFailure("Monaco readOnly did not become \(expected)")
        }
        try await waitForReadOnly(true)
        try check(press(panel, "e", 14, [.control,.command]) && pane.editing, "resume editing shortcut")
        try await waitForReadOnly(false)
        // Deliver two acknowledged snapshots and start composition before
        // either disk reply. The second save restores the original bytes, but
        // a close must still wait for the input method to finish.
        let beforeSaves = try Data(contentsOf: source)
        let restoredDraft = pane.draft
        var composingClose: Bool?
        func saveBeforeComposition() {
            pane.receiveDraft("intermediate draft")
            pane.save { _ in }
            pane.receiveDraft(restoredDraft)
            pane.save { _ in }
            web.evaluateJavaScript("dispatchEvent(new CompositionEvent('compositionstart'))")
            controller.closeIfAllowed { composingClose = $0 }
        }
        saveBeforeComposition()
        try await waitUntil("queued save during composition") { composingClose != nil }
        try check(try Data(contentsOf: source) == beforeSaves && !pane.dirty && !pane.isSaving &&
                  composingClose == false && pane.window === panel && pane.editing,
                  "composition must veto close without canceling an acknowledged save")
        _ = try await web.evaluateJavaScript("dispatchEvent(new CompositionEvent('compositionend'))")
        NomooShortcuts.current = try NomooShortcuts.validated(["panelLine":"ctrl+cmd+l", "openExternal":"", "toggleEditing":""])
        try check(primary.toolTip == primary.accessibilityLabel() &&
                  pane.editButton.toolTip == localized("Save and finish editing"), "unbound hints retain labels")
        try check(jump.toolTip == jump.title + " (⌃⌘L)", "line shortcut changed")
        let jumped = try withModalButton("Cancel") { press(panel, "l", 37, [.control,.command]) }
        try check(jumped, "remapped line shortcut opens the line dialog")
        NomooShortcuts.current = NomooShortcuts.defaults

        func insert(_ text: String) async throws {
            let old = pane.draft
            let _: Any? = try await web.evaluateJavaScript("""
                \(editor).executeEdits('test',[{range:{startLineNumber:2,startColumn:1,endLineNumber:2,endColumn:1},text:'\(text)'}])
                """)
            try await waitUntil("typing makes the panel dirty") { self.controller.hasUnsavedEdits && pane.draft != old }
        }
        try await insert("edited ")
        try check(press(panel, "s", 1, .command), "save shortcut handled")
        try await waitUntil("save completed") { !pane.dirty && !pane.isSaving }
        try check(try Data(contentsOf: source) == Data("first\r\nedited second\r\nthird".utf8),
                  "saving preserves CRLF and missing final newline")

        // Queue the edit and the native action in the same main-actor turn.
        // Waiting for the JS result here would hide the last-keystroke race.
        func queueInput(_ document: DocumentPane) throws {
            let surface = try require(document.codeView, "editable source for pending input")
            surface.evaluateJavaScript("""
                (() => {
                    const until = performance.now() + 300
                    while (performance.now() < until) {}
                    nomoo.editor('\(document.codeID)').executeEdits('test', [{
                        range:{startLineNumber:1,startColumn:1,endLineNumber:1,endColumn:1}, text:'draft '
                    }])
                })()
                """)
        }
        try queueInput(pane)
        try check(controller.showFile(child.appendingPathComponent("lazy.txt"), in: parent) && !pane.dirty,
                  "the switch returns before WebKit acknowledges pending input")
        var duplicate: [Bool] = []
        controller.closeIfAllowed { duplicate.append($0) }
        try check(duplicate == [false] && !controller.closeIfClean(), "a concurrent close cannot take over the switch")
        try await respond("Cancel", in: panel)
        try check(pane.window === panel && pane.dirty && pane.draft == "draft first\nedited second\nthird",
                  "canceling a file switch preserves the last queued input in the original pane")
        let external = Data("external writer wins".utf8)
        try external.write(to: source, options: .atomic)
        var saved: [Bool] = []
        var pendingClose: Bool?
        pane.save { saved.append($0) }
        controller.closeIfAllowed { pendingClose = $0 }
        try check(pane.isSaving && pendingClose == nil, "a close waits for the write already in flight")
        try await respond("Keep Editing", in: panel)
        try await waitUntil("conflict cancellation callback") { !saved.isEmpty && pendingClose != nil }
        try check(try Data(contentsOf: source) == external && controller.hasUnsavedEdits && saved == [false]
                  && pendingClose == false && panel.attachedSheet == nil,
                  "failed save preserves the file and in-panel draft")

        var closeResults: [Bool] = []
        // The local monitor sees the outside mouse-down before the workspace
        // row action. Both must use the same asynchronous editor review.
        let outside = try require(NSEvent.mouseEvent(with: .leftMouseDown,
            location: NSPoint(x: 380, y: 80), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: parent.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
            "outside mouse down")
        NSApp.sendEvent(outside)
        controller.closeForNavigation { closeResults.append($0) }
        try check(closeResults.isEmpty, "workspace navigation waits for the outside click review")
        try await respond("Cancel", in: panel)
        try await waitUntil("close cancellation callback") { !closeResults.isEmpty }
        try check(closeResults == [false] && parent.childWindows?.contains(panel) == true, "Cancel preserves the open panel")

        let draft = pane.draft
        let copy = root.appendingPathComponent("my recovered draft.txt")
        pane.save { saved.append($0) }
        try await respond("Save as New File", in: panel) { modal in
            let field = try self.require(self.views(NSTextField.self, in: modal.contentView).first { $0.isEditable },
                                         "the conflict dialog provides a filename field")
            try self.check(modal.makeFirstResponder(field), "the filename field takes input focus")
            let editor = try self.require(field.currentEditor() as? NSTextView, "the filename editor is active")
            editor.selectAll(nil)
            editor.insertText(copy.lastPathComponent, replacementRange: editor.selectedRange())
        }
        try await waitUntil("save copy callback") { saved == [false, true] }
        let expected = Data(draft.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        try check(panel.title == copy.lastPathComponent && !controller.hasUnsavedEdits,
                  "expected saved copy, got panel title \(panel.title) and files \(try files.contentsOfDirectory(atPath: root.path))")
        try check(try Data(contentsOf: copy) == expected, "the native conflict action saved the original draft bytes")
        try check(try Data(contentsOf: source) == external, "the native copy left the external version intact")
        try await insert("unsaved ")
        controller.closeIfAllowed { closeResults.append($0) }
        try await waitUntil("reviewing the unsaved draft") { panel.attachedSheet?.isVisible == true }
        let reviewed = pane.draft
        try queueInput(pane)
        try await respond("Discard", in: panel)
        try await waitUntil("late edit vetoes the earlier discard") { closeResults.count == 2 }
        try check(closeResults.last == false && pane.dirty && pane.draft == "draft " + reviewed && panel.isVisible,
                  "discard permission never transfers to newer input")
        controller.closeIfAllowed { closeResults.append($0) }
        try await respond("Discard", in: panel)
        try await waitUntil("discard callback") { closeResults == [false, false, true] }
        try check(parent.childWindows?.isEmpty != false, "Discard closes the panel")
        try check(try Data(contentsOf: copy) == expected, "discard kept the saved copy intact")
        try check(parent.firstResponder === terminal, "closing returns focus to the original responder")

        let markdown = root.appendingPathComponent("preview.md")
        let markdownText = "# Example\n\n-   Second"
        func markdownBytes(_ text: String) -> Data { Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8) }
        try markdownBytes(markdownText).write(to: markdown)
        try check(controller.showFile(markdown, in: parent), "first pane opens Markdown")
        let preview = try require(parent.childWindows?.first, "preview panel")
        try await waitUntil("Markdown document installed") { !self.views(DocumentPane.self, in: preview.contentView).isEmpty }
        let actions = views(NSButton.self, in:preview.contentView)
        let toggle = try require(actions.first { $0.toolTip == localized("Show Source") + " (⇧⌘M)" }, "preview shortcut")
        try check(actions.contains { $0.toolTip == localized("Headings") + " (⇧⌘O)" },
                  "outline hint matches binding")
        let reader = try require(views(DocumentPane.self, in:preview.contentView).first, "Markdown reader")
        try await waitUntil("Markdown ready") { reader.ready }
        reader.editButton.performClick(nil)
        try check(reader.editing && !reader.dirty, "Markdown enters editing without changes")
        try check(press(preview, "M", 46, [.command,.shift]), "toggle shortcut handled")
        try await waitUntil("preview hint follows source mode") { toggle.toolTip == localized("Show Preview") + " (⇧⌘M)" }
        try check(!reader.dirty && reader.draft == markdownText, "unmodified Markdown keeps list spacing and no final newline")
        try check(try Data(contentsOf: markdown) == markdownBytes(markdownText), "switching to source leaves CRLF bytes intact")
        try check(press(preview, "M", 46, [.command,.shift]), "return to preview")
        try await waitUntil("Milkdown ready again") { reader.ready }
        let editable = try await reader.web?.evaluateJavaScript("document.querySelector('.ProseMirror').isContentEditable")
        try check(editable as? Bool == true, "Markdown accepts input")
        // Simulate a busy WebKit process, with an edit queued before the tab
        // hides but delivered after the 400 ms preview reuse period.
        func editAndHide() {
            reader.web?.evaluateJavaScript("""
                (() => {
                    const until = performance.now() + 650
                    while (performance.now() < until) {}
                    document.execCommand("insertText", false, "切换前 ")
                })()
                """)
            preview.makeFirstResponder(toggle)
            reader.setPresented(false)
            reader.setPresented(false)
        }
        let hiddenPreviewReleased = { [weak web = reader.web] in web == nil }
        editAndHide()
        try await waitUntil("hidden Markdown flushed and released") {
            hiddenPreviewReleased() && reader.web == nil && reader.dirty && reader.draft.contains("切换前")
        }
        reader.setPresented(true)
        preview.makeFirstResponder(reader.responder)
        try await waitUntil("Markdown restored after release") { reader.ready }
        let restored = try await reader.web?.evaluateJavaScript("document.querySelector('.ProseMirror').textContent")
        try check((restored as? String)?.contains("切换前") == true, "restored preview contains last input")
        let releasedPreview = { [weak web = reader.web] in web == nil }
        // Deliberately navigate before the native bridge can receive the pending edit.
        func typeAndJump() throws {
            reader.web?.evaluateJavaScript("document.execCommand('insertText', false, '输入 ')")
            try check(controller.showFile(markdown, line: 3, in: parent), "jump to existing Markdown tab")
        }
        try typeAndJump()
        try await waitUntil("jump to source releases the preview and preserves the last input") {
            releasedPreview() && reader.draft.contains("输入") && reader.codeView != nil && reader.pendingLine == nil
        }
        let selectedLine = try await reader.codeView?.evaluateJavaScript("nomoo.editor('\(reader.codeID)').getSelection().startLineNumber")
        try check(selectedLine as? Int == 3, "direct jump selected the requested source line")
        let markdownDraft = reader.draft
        reader.saveAction()
        try await waitUntil("save switched Markdown") { !reader.dirty && !reader.isSaving }
        try check(try Data(contentsOf: markdown) == markdownBytes(markdownDraft), "save includes the final Markdown edit")
        try queueInput(reader)
        try check(!controller.canCloseWithoutPrompt() && !controller.closeIfClean() && reader.window === preview,
                  "noninteractive parent close keeps panel input without prompting")
        try await waitUntil("noninteractive close kept the pending edit") { reader.dirty }
        reader.saveAction()
        try await waitUntil("save after blocked panel close") { !reader.dirty && !reader.isSaving }
        try queueInput(reader)
        try check(press(preview, "w", 13, .command) && preview.isVisible && !reader.dirty,
                  "native close waits asynchronously for queued text")
        try await respond("Save", in: preview)
        try await waitUntil("saving the queued edit closes the panel on the first request") { !preview.isVisible }
        try check(try Data(contentsOf: markdown) == markdownBytes("draft draft " + markdownDraft), "close saves the last queued input exactly once")
        let html = root.appendingPathComponent("static.html")
        try Data("<h1>Static</h1><script>document.querySelector('h1').remove()</script>".utf8).write(to: html)
        try check(controller.showFile(html, in: parent), "open static HTML")
        try await waitUntil("HTML document installed") { !self.views(DocumentPane.self, in: self.parent.childWindows?.first?.contentView).isEmpty }
        let page = try require(views(DocumentPane.self, in: parent.childWindows?.first?.contentView).first, "HTML reader")
        try await waitUntil("static HTML ready") { page.ready }
        let isStatic = try await page.web?.evaluateJavaScript("!!document.querySelector('h1') && !window.webkit?.messageHandlers?.nomoo")
        try check(isStatic as? Bool == true, "HTML has no script execution or Markdown bridge")
        let htmlPreview = { [weak web = page.web] in web }
        page.setPresented(false)
        page.setPresented(true)
        try await Task.sleep(for: .milliseconds(500))
        try check(htmlPreview() != nil && page.web === htmlPreview(), "fast switch reused HTML preview")
        page.setPresented(false)
        try check(controller.closeIfClean(), "close hidden HTML synchronously")
        page.setPresented(true)
        try await waitUntil("closed preview cannot be revived") { htmlPreview() == nil && page.web == nil }
        try check(controller.showFile(source, in: parent), "first pane opens the file panel")
        let reused = try require(parent.childWindows?.first, "file panel reopened")
        try check(parent.makeFirstResponder(secondTerminal), "second pane takes focus")
        try check(controller.showFile(child.appendingPathComponent("lazy.txt"), in: parent), "second pane reuses the file panel")
        try check(parent.childWindows?.first === reused, "reused the same file panel")
        try check(press(reused, "w", 13, .command), "panel handles the close shortcut")
        try check(!reused.isVisible && parent.firstResponder === secondTerminal, "close restores the second source pane")
        let media = root.appendingPathComponent("Documents", isDirectory: true)
        try files.createDirectory(at: media, withIntermediateDirectories: true)
        let note = media.appendingPathComponent("Guide.md")
        try Data("# Nomoo\n\nSelect a file to preview it.\n\n- Markdown\n- HTML\n- Code".utf8).write(to: note)
        try Data("{\\rtf1 Hello}".utf8).write(to: media.appendingPathComponent("Text.rtf"))
        var opened: URL?
        controller.showTree(root: media, in: parent) { url, _, _ in opened = url }
        let browser = try require(parent.childWindows?.first, "browser")
        let tree = try require(views(FileOutline.self, in: browser.contentView).first, "file list")
        try await waitUntil("media listing") { tree.numberOfRows == 2 }
        tree.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try await waitUntil("system preview") { !self.views(SystemFilePreview.self, in: browser.contentView).isEmpty }
        try check(controller.canHandleShortcut("openExternal") && controller.canHandleShortcut("chooseExternal")
                  && !controller.canHandleShortcut("save"), "Quick Look exposes only the available file actions")
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try await waitUntil("rendered Markdown from tree") {
            self.views(DocumentPane.self, in: browser.contentView).contains { $0.isMarkdown && $0.ready && $0.web != nil }
        }
        try check(opened == nil && browser.firstResponder === tree, "single click stays in browser")
        let footer = try require(browser.contentView?.subviews.compactMap { $0 as? ShortcutHint }.first, "browser hints")
        try check(footer.accessibilityLabel()?.contains("↩") == true, "tree exposes Return")
        let displayed = try require(views(DocumentPane.self, in: browser.contentView).first, "preview hints")
        browser.layoutIfNeeded()
        try check(!displayed.editButton.isEnabled && !displayed.editing && displayed.editButton.image == nil,
                  "read-only preview omits unavailable editing shortcut")
        let savedKeys = NomooShortcuts.current
        NomooShortcuts.current = try NomooShortcuts.validated(["toggleEditing":""])
        browser.layoutIfNeeded()
        try check(displayed.editButton.image == nil, "unbound action removes key")
        NomooShortcuts.current = savedKeys
        try check(tree.sendAction(tree.doubleAction, to: tree.target), "double action")
        try check(opened?.resolvingSymlinksInPath() == note.resolvingSymlinksInPath() && !controller.isVisible, "handoff expected \(note), got \(String(describing: opened)), visible \(controller.isVisible)")
        controller.showTree(root: media, in: parent) { url, _, _ in opened = url }
        let transient = try require(parent.childWindows?.first, "reopened transient browser")
        func clickBlank(_ window: NSWindow) throws {
            let event = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 380, y: 50),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "click")
            NSApp.sendEvent(event)
        }
        try clickBlank(parent)
        try check(!transient.isVisible && !controller.isVisible && parent.childWindows?.contains(transient) != true,
                  "outside click closes and detaches the browser")
        parent.close()
    }

    private func waitUntil(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<60 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CheckFailure(label)
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return [view as? T].compactMap { $0 } + view.subviews.flatMap { views(type, in: $0) }
    }

    private func click(_ title: String, in window: NSWindow) throws {
        let button = try require(views(NSButton.self, in: window.contentView).first { $0.title == title && !$0.isHidden },
                                 "button \(title) is available")
        try check(button.isEnabled, "button \(title) is enabled")
        if title == "Cancel" { try check(button.toolTip == "Cancel (Esc / ⌘W)", "cancel hint") }
        if title == "Keep Editing" { try check(button.toolTip == "Keep Editing (↩ / Esc / ⌘W)", "safe default hint") }
        button.performClick(nil)
    }

    private func respond(_ title: String, in panel: NSWindow,
                         prepare: (NSWindow) throws -> Void = { _ in }) async throws {
        try await waitUntil("sheet for \(title)") { panel.attachedSheet?.isVisible == true }
        let sheet = try require(panel.attachedSheet, "save prompt remains attached to the file panel")
        try check(NSApp.modalWindow == nil, "file prompts keep other windows responsive")
        try prepare(sheet)
        try click(title, in: sheet)
        try await waitUntil("dismiss \(title)") { panel.attachedSheet !== sheet }
    }

    private func withModalButton<T>(_ title: String, prepare: @escaping (NSWindow) throws -> Void = { _ in },
                                    _ action: () throws -> T) throws -> T {
        var responded = false
        let deadline = Date().addingTimeInterval(3)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                if let window = NSApp.modalWindow, (try? prepare(window)) != nil,
                   (try? self?.click(title, in: window)) != nil {
                    responded = true
                    timer.invalidate()
                } else if Date() > deadline {
                    timer.invalidate()
                    NSApp.abortModal()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        let result = try action()
        try check(responded, "responded to native modal button \(title)")
        return result
    }

    private func check(_ condition: Bool, _ description: String) throws {
        if !condition { throw CheckFailure(description) }
    }

    private func require<T>(_ value: T?, _ description: String) throws -> T {
        guard let value else { throw CheckFailure(description) }
        return value
    }
}

@main
struct FilePanelSmokeApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = FilePanelSmoke()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

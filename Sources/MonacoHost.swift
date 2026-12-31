import AppKit
import WebKit

// A transparent window-local surface. Native headers, dividers and terminals
// remain outside its hit regions, even when source panes are non-contiguous.
@MainActor
final class MonacoHost: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    private static let hosts = NSHashTable<MonacoHost>.weakObjects()
    private static var preferences = EditorPreferences()
    static func canFormat(_ file: URL) -> Bool {
        ["json","jsonc","html","htm","css","scss","less"].contains(file.pathExtension.lowercased()) ||
            preferences.formatters.arguments(for: file, line: nil) != nil
    }

    static func configure(_ value: EditorPreferences) {
        preferences = value
        for host in hosts.allObjects where host.ready {
            for id in host.visible {
                host.panes.object(forKey: id as NSString)?.refreshEditorHints()
            }
            host.preferencesPending = true
            host.schedule()
        }
    }

    private func applyPreferences() {
        guard let surface else { return }
        var rules = Self.preferences.bindings
        for (id,key) in NomooShortcuts.current where id.hasPrefix("nomoo.") && !key.isEmpty {
            rules.append(["command":id == "nomoo.format" ? "nomoo.formatFocused" : id,"key":key])
        }
        let config: [String:Any] = ["settings":Self.preferences.settings, "keybindings":rules,
                                    "formatLabel":localized("Format Document or Selection")]
        surface.callAsyncJavaScript("nomoo.configure(config)", arguments: ["config": config],
                                    in: nil, in: .page, completionHandler: nil)
    }

    private var formatJobs = [String:Task<String,Error>]()
    private weak var container: NSView?
    private let panes = NSMapTable<NSString, DocumentPane>.strongToWeakObjects()
    private var loaded = Set<String>()
    private enum Recovery { case pending, failed }
    private var recovering = [String: Recovery]()
    // Use a new identity on every hide. A WebKit reply from a previous
    // visit must not evict a tab that has since been activated and hidden again.
    private final class Inactive {
        let id: String
        let bytes: Int
        @MainActor init(_ pane: DocumentPane) {
            id = pane.codeID
            bytes = pane.draft.utf8.count
        }
    }
    private var inactive: [Inactive] = []
    private var trimming = false
    private static let recentLimit = 16
    private static let recentBytes = 4 * 1024 * 1024
    private var visible = Set<String>()
    // Several panes share this surface. A reply for the previous pane can
    // cross a newer native selection while WebKit is restoring window focus.
    private var focusRevision = 0
    private var pendingFocus: String?
    private var scheduled = false
    private var idle: DispatchWorkItem?
    private var ready = false
    private var surface: CodeSurface?
    var web: WKWebView? { surface }

    // AppKit can lay out the same panes repeatedly across different run-loop
    // turns. Keep only geometry and presentation inputs, never panes or drafts.
    private struct Slot: Equatable {
        let rect: NSRect
        let top: CGFloat
        let style: ContentStyle
        let editing: Bool
        let file: URL
    }
    private var rendered = [String: Slot]()
    private var preferencesPending = true

    init(container: NSView) { self.container = container }

    func present(_ pane: DocumentPane) {
        guard let container, visible.insert(pane.codeID).inserted else { return }
        inactive.removeAll { $0.id == pane.codeID }
        idle?.cancel()
        idle = nil
        panes.setObject(pane, forKey: pane.codeID as NSString)
        if surface == nil {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            FileEditorInput.observeComposition(in: config)
            config.userContentController.addScriptMessageHandler(WeakBridge(self), contentWorld: .page, name: "code")
            let view = CodeSurface(frame: container.bounds, configuration: config)
            view.autoresizingMask = [.width, .height]
            view.setValue(false, forKey: "drawsBackground")
            view.navigationDelegate = self
            surface = view
            guard let url = Bundle.main.url(forResource: "NomooCode", withExtension: "html") else {
                failed("NomooCode.html")
                return
            }
            view.loadFileURL(url, allowingReadAccessTo: url)
        }
        if let view = surface {
            view.isHidden = false
            if container.subviews.last !== view { container.addSubview(view, positioned: .above, relativeTo: nil) }
        }
        schedule()
    }

    private func discardModel(_ id: String) {
        panes.removeObject(forKey: id as NSString)
        inactive.removeAll { $0.id == id }
        recovering[id] = nil
        guard loaded.remove(id) != nil else { return }
        web?.callAsyncJavaScript("nomoo.remove(id)", arguments: ["id": id], in: nil, in: .page, completionHandler: nil)
    }

    func hide(_ pane: DocumentPane, discard: Bool = false) {
        let id = pane.codeID
        guard visible.contains(id) || loaded.contains(id) else { return }
        formatJobs[id]?.cancel()
        if discard {
            discardModel(id)
        } else if visible.contains(id), loaded.contains(id) {
            inactive.append(Inactive(pane))
        } else if !loaded.contains(id) {
            panes.removeObject(forKey: id as NSString)
            DispatchQueue.main.async { [weak pane] in pane?.reclaimIfUnused() }
        }
        if pendingFocus == id { pendingFocus = nil }
        if visible.remove(id) != nil { schedule() }
        trimModels()
        if visible.isEmpty {
            surface?.isHidden = true
            if loaded.isEmpty { releaseSurface() }
            else { scheduleIdleRelease() }
        }
    }

    // A transient bridge failure or IME composition can outlast the first
    // deadline. Retry once, without polling a stalled WebView indefinitely.
    private func scheduleIdleRelease(retrying: Bool = false) {
        guard idle == nil else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.visible.isEmpty, let timer = self.idle else { return }
            self.afterPendingInput { host, ok in
                guard host.visible.isEmpty, host.idle === timer else { return }
                host.idle = nil
                if ok { host.releaseSurface() }
                else if !retrying { host.scheduleIdleRelease(retrying: true) }
            }
        }
        idle = task
        DispatchQueue.main.asyncAfter(deadline: .now() + (retrying ? 2 : 20), execute: task)
    }

    func draftIsCurrent(_ pane: DocumentPane) -> Bool { recovering[pane.codeID] == nil }

    func retryRecoveryIfNeeded(_ pane: DocumentPane) {
        if recovering[pane.codeID] == .failed { recoverDraft(pane) }
    }

    func inputChannel(for pane: DocumentPane) -> FileEditorInput.Channel? {
        guard let surface, loaded.contains(pane.codeID) else { return nil }
        return .init(view: surface, name: "code")
    }

    private func afterPendingInput(_ action: @escaping (MonacoHost, Bool) -> Void) {
        guard let surface, ready else { action(self, true); return }
        FileEditorInput.Channel(view: surface, name: "code").acknowledge { [weak self, weak surface] ok in
            guard let self, let surface, self.surface === surface else { return }
            action(self, ok && self.recovering.isEmpty)
        }
    }

    private func trimModels() {
        guard !trimming else { return }
        var bytes = 0
        var keep = 0
        for item in inactive.reversed() {
            bytes += item.bytes
            guard keep < Self.recentLimit, bytes <= Self.recentBytes else { break }
            keep += 1
        }
        guard inactive.count > keep else { return }
        let expired = inactive.prefix(inactive.count - keep)
        trimming = true
        afterPendingInput { host, ok in
            host.trimming = false
            guard ok else { return }
            for item in expired where host.inactive.contains(where: { $0 === item }) {
                let pane = host.panes.object(forKey: item.id as NSString)
                host.discardModel(item.id)
                pane?.reclaimIfUnused()
            }
            if host.visible.isEmpty && host.loaded.isEmpty { host.releaseSurface() }
            else { host.trimModels() }
        }
    }

    private func releaseSurface() {
        let hidden = inactive.compactMap { panes.object(forKey: $0.id as NSString) }
        trimming = false
        idle?.cancel()
        idle = nil
        for job in formatJobs.values { job.cancel() }
        surface?.navigationDelegate = nil
        surface?.stopLoading()
        surface?.removeFromSuperview()
        surface = nil
        ready = false
        panes.removeAllObjects()
        rendered.removeAll()
        preferencesPending = true
        loaded.removeAll()
        recovering.removeAll()
        inactive.removeAll()
        for pane in hidden { pane.reclaimIfUnused() }
    }

    func modifierChanged(_ command: Bool) {
        guard ready, !visible.isEmpty else { return }
        surface?.callAsyncJavaScript("nomoo.modifier(down)", arguments: ["down": command],
                                     in: nil, in: .page, completionHandler: nil)
    }

    func setDraggingTab(_ dragging: Bool) { surface?.draggingTab = dragging }

    func cancelFocus() { pendingFocus = nil }

    func focus(_ pane: DocumentPane) -> NSView? {
        guard visible.contains(pane.codeID) else { return nil }
        focusRevision += 1
        pendingFocus = pane.codeID
        schedule()
        return surface
    }

    func schedule() {
        guard !scheduled, ready, !visible.isEmpty || !rendered.isEmpty else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.sync()
        }
    }

    private func sync() {
        guard let surface, ready else { return }
        var layout = [String: Slot]()
        var needsUpdate = pendingFocus != nil
        for id in visible {
            guard let pane = panes.object(forKey: id as NSString), pane.window != nil else { continue }
            let r = surface.convert(pane.editorBounds, from: pane).integral
            if r.isEmpty { continue }
            let top = surface.isFlipped ? r.minY : surface.bounds.height - r.maxY
            layout[id] = Slot(rect: r, top: top, style: pane.contentStyle, editing: pane.editing, file: pane.fileURL)
            if !loaded.contains(id) || pane.pendingLine != nil || pane.pendingOffset != nil { needsUpdate = true }
        }
        if preferencesPending && !layout.isEmpty {
            applyPreferences()
            preferencesPending = false
            needsUpdate = true
        }
        guard needsUpdate || layout != rendered else { return }
        rendered = layout
        surface.regions = layout.values.map(\.rect)
        var items = [[String: Any]]()
        for id in layout.keys.sorted() {
            guard let slot = layout[id], let pane = panes.object(forKey: id as NSString) else { continue }
            let r = slot.rect, style = slot.style
            var item: [String: Any] = [
                "id": id, "x": r.minX, "top": slot.top, "w": r.width, "h": r.height,
                "size": style.size, "family": style.family, "thick": style.thick, "height": style.height,
                "ligatures": style.ligatures, "wrap": style.wrap, "editing": slot.editing,
                "external": Self.preferences.formatters.arguments(for:slot.file,line:nil) != nil,
                "line": pane.pendingLine ?? 0
            ]
            if loaded.insert(id).inserted {
                item["name"] = pane.fileURL.lastPathComponent
                item["text"] = pane.draft
                item["offset"] = pane.codeOffset ?? 0
                item["y"] = pane.codeY
            }
            if let offset = pane.pendingOffset {
                item["jump"] = offset
                pane.codeOffset = offset
                pane.pendingOffset = nil
            }
            pane.pendingLine = nil
            items.append(item)
        }
        let focus = pendingFocus ?? ""
        pendingFocus = nil
        surface.callAsyncJavaScript("nomoo.update(items,focus,revision)", arguments: ["items": items, "focus": focus, "revision":focusRevision],
                                    in: nil, in: .page) { [weak self, weak surface] result in
            guard let self, let surface, self.surface === surface else { return }
            if case .failure(let error) = result { self.failed(error.localizedDescription) }
        }
    }

    // An invalid delta needs a full resync. Send the snapshot on the same
    // ordered stream as later edits, never apply a late JS return value.
    private func recoverDraft(_ pane: DocumentPane) {
        guard let surface else { return }
        recovering[pane.codeID] = .pending
        surface.callAsyncJavaScript("""
            const snapshot = nomoo.flush(id)
            if (typeof snapshot !== 'string') throw Error('Missing editor model')
            await window.webkit.messageHandlers.code.postMessage({id, snapshot})
            """, arguments: ["id": pane.codeID], in: nil, in: .page) { [weak self, weak pane, weak surface] result in
                guard let self, let pane, let surface, self.surface === surface,
                      self.recovering[pane.codeID] == .pending, case .failure = result else { return }
                self.recovering[pane.codeID] = .failed
                FileEditorInput.reportFailure(in: pane.window)
            }
    }

    private func failed(_ reason: String) {
        for id in visible { panes.object(forKey: id as NSString)?.showCodeError(reason) }
        visible.removeAll()
        releaseSurface()
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard view === surface else { return }
        ready = true
        Self.hosts.add(self)
        schedule()
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if view === surface { failed(error.localizedDescription) }
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if view === surface { failed(error.localizedDescription) }
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        guard view === surface else { return }
        let active = visible.compactMap { panes.object(forKey: $0 as NSString) }
        visible.removeAll()
        releaseSurface()
        active.forEach(present)
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = Bundle.main.url(forResource: "NomooCode", withExtension: "html")
        decisionHandler(action.request.url == url && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }

    private final class WeakBridge: NSObject, WKScriptMessageHandlerWithReply {
        weak var host: MonacoHost?
        init(_ host: MonacoHost) { self.host = host }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard let host else { replyHandler(nil, nil); return }
            host.userContentController(controller, didReceive: message, replyHandler: replyHandler)
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        var reply: [String: Int]?
        var asynchronous = false
        defer { if !asynchronous { replyHandler(reply, nil) } }
        guard message.webView === surface, message.frameInfo.isMainFrame,
              let data = message.body as? [String: Any], let id = data["id"] as? String,
              loaded.contains(id), let pane = panes.object(forKey: id as NSString) else { return }
        if let input = data["formatInput"] as? String {
            guard pane.editing, visible.contains(id), formatJobs[id] == nil,
                  let command = Self.preferences.formatters.arguments(for:pane.fileURL,line:nil) else { return }
            let file = pane.fileURL
            let job = Task.detached(priority:.userInitiated) {
                try FileFormatter.run(command,file:file,input:input)
            }
            asynchronous = true
            formatJobs[id] = job
            Task { @MainActor [weak self] in
                let result = await job.result
                self?.formatJobs[id] = nil
                switch result {
                case .success(let text): replyHandler(["text":text],nil)
                case .failure(let error): replyHandler(["error":(error as? FileFormatter.Failure)?.rawValue ?? "failed"],nil)
                }
            }
            return
        }
        if let status = data["formatStatus"] as? String, visible.contains(id) {
            let label = ["done":"Formatted", "unchanged":"Already formatted", "changed":"Draft changed. Formatting skipped.",
                         "multiple":"Select a single range to format.", "missing":"Formatter not found",
                         "timeout":"Formatter timed out", "invalid":"Invalid formatter output", "tooLarge":"Formatting exceeds 1 MiB",
                         "unsupported":"Set a formatter in Settings → Editor → Formatting."][status] ?? "Formatting failed"
            pane.showCodeError(localized(label))
            return
        }
        if let snapshot = data["snapshot"] as? String, recovering.removeValue(forKey: id) != nil {
            pane.receiveDraft(snapshot)
        }
        if let changes = data["changes"] as? [[Any]], pane.editing {
            guard recovering[id] == nil else { return }
            let next = NSMutableString(string: pane.draft)
            for change in changes {
                guard change.count == 3, let start = change[0] as? Int, let length = change[1] as? Int,
                      let text = change[2] as? String, start >= 0, length >= 0,
                      start <= next.length, length <= next.length - start else { recoverDraft(pane); return }
                next.replaceCharacters(in: NSRange(location: start, length: length), with: text)
            }
            pane.receiveDraft(next as String)
            if let offset = data["edited"] as? Int { pane.onEditLocation?(offset,true) }
        }
        if pane.pendingLine == nil, pane.pendingOffset == nil,
           let offset = data["offset"] as? Int, let y = data["y"] as? Double, let line = data["line"] as? Int {
            pane.codeOffset = offset
            pane.codeY = y
            pane.codeLine = line
        }
        guard visible.contains(id) else { return }
        if let revision = data["focus"] as? Int, revision == focusRevision,
           let surface, surface.window?.firstResponder === surface, surface.window?.isKeyWindow == true {
            pane.onFocus?()
        }
        if let text = data["text"] as? String, let offset = data["offset"] as? Int,
           let (link, range) = ReferenceFinder(pane.fileURL.deletingLastPathComponent()).match(in: text, at: offset) {
            reply = ["start": range.location, "end": NSMaxRange(range)]
            if data["open"] as? Bool == true { pane.openReference?(link, data["external"] as? Bool == true) }
        }
    }
}

private final class CodeSurface: WKWebView {
    // Leave split and zoom to the native menus, even with Monaco's default keymap.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let id = NomooShortcuts.action(event), !id.hasPrefix("nomoo."),
           !["cut","copy","paste","selectAll","undo","redo","find"].contains(id) { return false }
        return super.performKeyEquivalent(with: event)
    }
    var draggingTab = false
    var regions = [NSRect]()
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !draggingTab else { return nil }
        let local = convert(point, from: superview)
        return regions.contains(where: { $0.contains(local) }) ? super.hitTest(point) : nil
    }
}

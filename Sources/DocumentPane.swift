import AppKit
import WebKit

// The native document owns the draft. Source editors share one surface per window. Previews remain isolated.
@MainActor
final class DocumentPane: NSView, WKNavigationDelegate {
    // Live panes can share WebKit's ephemeral session. Do not pin it after the last pane closes.
    private static weak var session: WKWebsiteDataStore?
    private static let markdownPage = Bundle.main.url(forResource: "NomooMarkdown", withExtension: "html")
    private var document: FileDocument
    private(set) var draft: String
    private(set) var dirty = false
    private var saveCallbacks: [(Bool) -> Void] = []
    private var queuedDraft: String?
    private var reclaimAfterSave = false
    var isSaving: Bool { !saveCallbacks.isEmpty }
    var contentStyle = ContentStyle() {
        didSet {
            guard contentStyle != oldValue else { return }
            if sourceMode && presented { host.schedule() }
            if let web { stylePreview(web) }
        }
    }

    private func stylePreview(_ view: WKWebView) {
        let style = contentStyle
        view.callAsyncJavaScript("""
            // Keep the original inline declarations in the isolated client world.
            // Restoring defaults must also restore the document's own typography.
            const originals = globalThis.nomooOriginals ??= new WeakMap();
            // Cache fixed-size author rules once per static HTML document. Relative
            // sizes already follow the base font. Keep layout dimensions unchanged.
            if (!markdown && document.body) {
                if (!globalThis.nomooTypography) {
                    const rules = [];
                    function collect(css) {
                        if (!css) return;
                        const px = css.fontSize;
                        if (px.endsWith("px") || css.fontFamily) {
                            rules.push([css, px, css.getPropertyPriority("font-size"),
                                        css.fontFamily, css.getPropertyPriority("font-family")]);
                        }
                    }
                    function visit(list) {
                        for (const rule of list) {
                            if (rule.type === CSSRule.STYLE_RULE) collect(rule.style);
                            if (rule.cssRules) visit(rule.cssRules);
                        }
                    }
                    for (const sheet of document.styleSheets) {
                        try { visit(sheet.cssRules); } catch {}
                    }
                    for (const el of document.querySelectorAll("body [style]")) collect(el.style);
                    globalThis.nomooTypography = { rules, base: parseFloat(getComputedStyle(document.body).fontSize) || 16 };
                }
                const {rules, base} = globalThis.nomooTypography;
                for (const [css, px, priority, name, familyPriority] of rules) {
                    if (px.endsWith("px")) css.setProperty("font-size", size ? parseFloat(px) * size / base + "px" : px, priority);
                    if (name) css.setProperty("font-family", family ? JSON.stringify(family) + ", monospace" : name, familyPriority);
                }
            }
            const elements = markdown ? [document.documentElement] : [document.documentElement, document.body];
            for (const el of elements) {
                if (!el) continue;
                if (!originals.has(el)) originals.set(el, el.style.cssText);
                const css = el.style;
                css.cssText = originals.get(el);
                if (!markdown) css.setProperty("background", "transparent", "important");
                if (family) css.setProperty("font-family", JSON.stringify(family) + ", monospace", "important");
                if (size) css.setProperty("font-size", size + "px", "important");
                if (thick) css.setProperty("font-weight", "500", "important");
                if (!ligatures) css.setProperty("font-variant-ligatures", "none", "important");
                if (height) css.setProperty("line-height", String(1.62 * (1 + height / 100)), "important");
                if (markdown && family) css.setProperty("--nomoo-code-font", JSON.stringify(family));
            }
            // WebKit adopts a new window appearance asynchronously. Resolve the
            // contrast in WebKit, after media queries and author styles update.
            if (!markdown && document.body) {
                if (!globalThis.nomooInk) {
                    const scheme = matchMedia("(prefers-color-scheme: light)");
                    const ink = elements.map(el => [el, el.style.color, el.style.getPropertyPriority("color")]);
                    const adjust = () => {
                        for (const [el, color, priority] of ink) {
                            el.style.setProperty("color", color, priority);
                            const rgb = getComputedStyle(el).color.match(/[0-9.]+/g)?.map(Number);
                            if (!rgb || rgb.length < 3) continue;
                            const brightness = (0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]) / 255;
                            if (scheme.matches ? brightness > .55 : brightness < .52)
                                el.style.setProperty("color", scheme.matches ? "#17202a" : "#eeeeee", "important");
                        }
                    };
                    scheme.addEventListener("change", adjust);
                    globalThis.nomooInk = adjust;
                }
                globalThis.nomooInk();
            }
            """, arguments: ["family": style.family, "size": style.size, "thick": style.thick,
                              "ligatures": style.ligatures, "height": style.height, "markdown": isMarkdown],
            in: nil, in: .defaultClient, completionHandler: nil)
    }

    let codeID = UUID().uuidString
    private let host: MonacoHost
    var codeView: WKWebView? { sourceMode ? host.web : nil }
    func findInSource() -> Bool {
        guard let codeView else { return false }
        codeView.callAsyncJavaScript("nomoo.find(id)", arguments: ["id": codeID], in: nil, in: .page, completionHandler: nil)
        return true
    }
    var fileURL: URL { document.url }
    // A line request stays authoritative until Monaco reports its UTF-16
    // offset. Saving a provisional zero would restore the first line instead.
    var codeOffset: Int?
    var codeY = 0.0
    var codeLine = 1
    var onEditLocation: ((Int, Bool) -> Void)?
    private var pendingRichOffset: Int?
    var pendingOffset: Int?
    func jump(to offset: Int, source: Bool, focus: Bool = true) {
        if !source && isMarkdown {
            pendingRichOffset = offset
            if sourceMode { toggleMode() } else { jumpInPreview() }
            return
        }
        pendingRichOffset = nil
        pendingLine = nil
        pendingOffset = max(0,offset)
        if !sourceMode { showSource() }
        host.schedule()
        if focus { window?.makeFirstResponder(responder) }
    }
    private func jumpInPreview() {
        guard ready, let web, let offset = pendingRichOffset else { return }
        pendingRichOffset = nil
        web.callAsyncJavaScript("jumpToEdit(offset)",arguments:["offset":offset],in:nil,in:.page,completionHandler:nil)
    }
    var pendingLine: Int?
    var editorBounds: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 28)) }
    var onFocus: (() -> Void)?
    var ownsFocus: (() -> Bool)?
    var onChange: (() -> Void)?
    var onReclaim: ((DocumentPane) -> Void)?

    func reclaimIfUnused() {
        guard !isSaving else { reclaimAfterSave = true; return }
        guard !presented, !closed, !dirty, web == nil else { return }
        onReclaim?(self)
    }
    // Both window types use the same availability for menus and dispatch
    // before WebKit can consume the key.
    func canHandleShortcut(_ id: String) -> Bool {
        guard presented, !closed, window?.attachedSheet == nil else { return false }
        switch id {
        case "find": return codeView != nil
        case "save": return editing
        case "preview": return supportsPreview
        case "outline": return isMarkdown
        case "toggleEditing": return editButton.isEnabled
        case "panelLine": return true
        default: return external.canHandleShortcut(id)
        }
    }

    func handleShortcut(_ id: String) -> Bool {
        guard canHandleShortcut(id) else { return false }
        switch id {
        case "find": return findInSource()
        case "save": saveAction()
        case "preview": toggleMode()
        case "outline": showOutline()
        case "toggleEditing": toggleEditing()
        case "panelLine": askForLine()
        default: return external.handleShortcut(id)
        }
        return true
    }

    private func askForLine() {
        let field = NSTextField(string: String(codeLine))
        field.frame.size = NSSize(width: 160, height: 24)
        let alert = NomooAlert()
        alert.messageText = localized("Go to Line")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: localized("Go"))
        alert.addCancelButton("Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              let line = Int(field.stringValue), line > 0 else { return }
        guard presented, window?.attachedSheet == nil else { return }
        showSource(line: line)
        window?.makeFirstResponder(responder)
    }

    @objc private func keysChanged() {
        refreshButtonHints()
    }
    var onConflict: ((FileDocument, @escaping (String?) -> Void) -> Void)?
    var canSaveCopy: ((URL) -> Bool)?
    private(set) var pendingCopyURL: URL?
    var onSavedCopy: ((FileDocument) -> Void)?
    var openReference: ((String, Bool) -> Void)?
    func receiveDraft(_ value: String) {
        guard editing, !closed else { return }
        draft = value
        // Updating the panel, navigation and shutdown checks can all ask about
        // the same edit. Compare with the saved bytes once per revision.
        let changed = value.utf8.count != document.text.utf8.count || document.isDirty(value)
        if changed != dirty || hasCodeMessage {
            dirty = changed
            updateStatus()
        }
    }
    private var hasCodeMessage = false
    func showCodeError(_ message: String) {
        hasCodeMessage = true
        needsLayout = true
        status.stringValue = message
    }

    private let keyHints = ShortcutHint()
    private let outline = NSButton()
    private let mode = NSButton()
    let isMarkdown: Bool
    private let isHTML: Bool
    var supportsPreview: Bool { isMarkdown || isHTML }
    private(set) var editing = false
    let editButton = NSButton()
    private let saveButton = NSButton()
    private let external = FileOpenControl()
    private let status = NSTextField(labelWithString: "")
    private(set) var web: WKWebView?
    private(set) var ready = false
    private var presented = false
    private var closed = false
    private var sourceMode: Bool
    private var scrollY = 0.0
    private var cursor = 1
    private var releaseWork: DispatchWorkItem?
    private(set) var headings: [(title: String, level: Int, line: Int)] = []
    var readingPosition: ReadingPosition? {
        if sourceMode {
            guard pendingLine == nil, let offset = pendingOffset ?? codeOffset else { return nil }
            return ReadingPosition(source: true, offset: offset, scrollY: codeY)
        }
        return ReadingPosition(source: false, offset: cursor, scrollY: scrollY)
    }

    func restore(_ position: ReadingPosition) {
        if sourceMode {
            pendingLine = nil
            codeOffset = min(max(position.offset, 0), (draft as NSString).length)
            codeY = max(0, position.scrollY)
        } else {
            cursor = max(1, position.offset)
            scrollY = max(0, position.scrollY)
        }
    }

    var responder: NSView { sourceMode ? (host.focus(self) ?? self) : (web ?? self) }

    init(document: FileDocument, frame: NSRect, host: MonacoHost, isMarkdown: Bool, line: Int?,
         resumeEditing: Bool? = nil) {
        self.document = document
        draft = document.text
        self.host = host
        pendingLine = line
        codeOffset = line == nil ? 0 : nil
        self.isMarkdown = isMarkdown
        isHTML = ["html", "htm"].contains(document.url.pathExtension.lowercased())
        sourceMode = !(isMarkdown || isHTML) || line != nil
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self,selector:#selector(keysChanged),name:NomooShortcuts.changed,object:nil)
        editing = document.isEditable && (resumeEditing ?? !supportsPreview)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        addSubview(status)
        addSubview(keyHints)
        for (button, icon, title, action) in [
            (outline, "list.bullet.indent", localized("Headings"), #selector(showOutline)),
            (mode, "chevron.left.forwardslash.chevron.right", localized("Show Source"), #selector(toggleMode)),
            (saveButton, "square.and.arrow.down", localized("Save"), #selector(saveAction))
        ] {
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            button.toolTip = title
            button.isBordered = false
            button.target = self
            button.action = action
            addSubview(button)
        }
        editButton.target = self
        editButton.action = #selector(toggleEditing)
        editButton.bezelStyle = .accessoryBarAction
        editButton.controlSize = .small
        editButton.font = .systemFont(ofSize: 12, weight: .medium)
        addSubview(editButton)
        external.prepare = { [weak self] send in
            self?.onFocus?()
            self?.afterWebInput { pane in
                ExternalFileOpen.confirm(pane.fileURL, dirty: pane.dirty, save: pane.save) {
                    guard !pane.closed else { return }
                    // Conflict recovery may have saved the draft under a new name.
                    send(pane.fileURL, pane.sourceMode ? pane.codeLine : nil)
                }
            }
        }
        addSubview(external)
        outline.isHidden = !isMarkdown
        mode.isHidden = !supportsPreview
        refreshButtonHints()
        updateStatus()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let y = max(0, bounds.height - 28)
        let density = bounds.width >= 630 ? 2 : bounds.width >= 395 ? 1 : 0
        if toolbarDensity != density { styleToolbar(density) }
        let outlineWidth = buttonWidth(outline)
        let editWidth = density == 0 ? 28 : max(60, buttonWidth(editButton))
        let saveWidth = buttonWidth(saveButton)
        let modeWidth = buttonWidth(mode)
        outline.frame = NSRect(x: 8, y: y, width: outlineWidth, height: 28)
        editButton.frame = NSRect(x: bounds.width - editWidth - 8, y: y + 2, width: editWidth, height: 24)
        saveButton.frame = NSRect(x: editButton.frame.minX - saveWidth - 4, y: y, width: saveWidth, height: 28)
        let end = editing ? saveButton.frame.minX : editButton.frame.minX
        mode.frame = NSRect(x: end - modeWidth - 4, y: y, width: modeWidth, height: 28)
        external.frame = NSRect(x: (supportsPreview ? mode.frame.minX : end) - 50, y: y + 2, width: 48, height: 24)
        let x: CGFloat = isMarkdown ? outline.frame.maxX + 6 : 14
        let available = max(0, external.frame.minX - x - 6)
        let width = hasCodeMessage ? 0 : min(keyHints.preferredWidth, max(0, available - 130))
        keyHints.frame = NSRect(x: x + available - width, y: y + 3, width: width, height: 22)
        keyHints.isHidden = width == 0
        status.frame = NSRect(x: x, y: y + 6, width: max(0, available - width - 4), height: 16)
        web?.frame = editorBounds
        if presented && sourceMode { host.schedule() }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        if presented && sourceMode { host.schedule() }
    }

    private var toolbarDensity = -1

    private func buttonWidth(_ button: NSButton) -> CGFloat {
        toolbarDensity == 0 ? 28 : max(28, ceil(button.fittingSize.width) + 6)
    }

    private func styleToolbar(_ density: Int) {
        toolbarDensity = density
        for (button, id, label) in [(outline, "outline", "Headings"),
                                    (mode, "preview", sourceMode ? "Preview" : "Source"),
                                    (saveButton, "save", "Save")] {
            let key = density == 2 && button.isEnabled ? ShortcutHint.Item.binding(id, label)?.key : nil
            button.font = .systemFont(ofSize: 11)
            button.title = density == 0 ? "" : localized(label) + (key.map { "  " + $0 } ?? "")
            button.imagePosition = density == 0 ? .imageOnly : .imageLeading
            button.setAccessibilityLabel(localized(label))
        }
        editButton.setAccessibilityLabel(editButton.title)
        if density == 0 {
            editButton.image = NSImage(systemSymbolName: editing ? "checkmark" : "pencil", accessibilityDescription: editButton.title)
            editButton.imagePosition = .imageOnly
        } else {
            let key = density == 2 && editButton.isEnabled ? ShortcutHint.Item.binding("toggleEditing", "Edit")?.key : nil
            ShortcutHint.decorate(editButton, keys: key.map { [$0] } ?? [])
        }
    }

    func refreshEditorHints() {
        toolbarDensity = -1
        keyHints.show([sourceMode && editing && MonacoHost.canFormat(document.url) ? .binding("nomoo.format", "Format") : nil])
        needsLayout = true
    }

    private func refreshButtonHints() {
        refreshEditorHints()
        outline.toolTip = NomooShortcuts.tooltip(localized("Headings"),"outline")
        saveButton.toolTip = NomooShortcuts.tooltip(localized("Save"),"save")
        refreshEditHint()
        refreshModeHint()
    }

    func refreshLanguage() {
        refreshButtonHints()
        external.refreshLanguage()
        updateStatus()
    }

    private func updateStatus() {
        hasCodeMessage = false
        onChange?()
        let edited = dirty
        saveButton.isHidden = !editing
        saveButton.isEnabled = edited && editing && !isSaving
        let canEdit = !isSaving && document.isEditable && (isHTML || sourceMode || ready)
        let editTitle = editing ? localized("Done") : localized("Edit")
        if editButton.isEnabled != canEdit || editButton.title != editTitle {
            editButton.isEnabled = canEdit
            editButton.title = editTitle
            refreshEditHint()
        }
        let preview = isHTML ? localized("HTML Preview") : "Markdown"
        let label = supportsPreview ? (sourceMode ? localized("Source") : ready ? preview : localized("Loading…")) : document.url.lastPathComponent
        let state = editing ? (edited ? "Edited" : "Editing") : "Read only"
        status.stringValue = label + " · " + localized(isSaving ? "Saving…" : state)
        refreshModeHint()
        refreshEditorHints()
    }

    private func refreshEditHint() {
        let title = editing ? localized("Save and finish editing") : localized("Edit")
        let hint = editButton.isEnabled ? NomooShortcuts.tooltip(title, "toggleEditing") : title
        if editButton.toolTip != hint { editButton.toolTip = hint }
    }

    private func refreshModeHint() {
        guard supportsPreview else { return }
        let title = sourceMode ? localized("Show Preview") : localized("Show Source")
        let hint = NomooShortcuts.tooltip(title,"preview")
        guard mode.toolTip != hint else { return }
        mode.toolTip = hint
        mode.image = NSImage(systemSymbolName: sourceMode ? "doc.richtext" : "chevron.left.forwardslash.chevron.right",
                             accessibilityDescription: title)
    }

    @objc private func toggleEditing() {
        guard document.isEditable else { return }
        onFocus?()
        if editing {
            afterWebInput { [weak previous = window?.firstResponder] pane in
                guard pane.editing else { return }
                pane.save { saved in
                    guard saved, !pane.closed, pane.editing else { return }
                    // All source panes share a WKWebView, so the first responder
                    // alone cannot distinguish moving to an adjacent editor.
                    let focus = pane.window?.firstResponder === previous && pane.window?.attachedSheet == nil
                        && pane.ownsFocus?() != false
                    let preview = pane.isHTML && pane.sourceMode
                    pane.setEditing(false, focus: focus && !preview)
                    if preview { pane.showPreview(focus: focus) }
                }
            }
        } else {
            if isHTML && !sourceMode { showSource() }
            setEditing(true)
        }
    }

    private func setEditing(_ enabled: Bool, focus: Bool = true) {
        editing = enabled
        if sourceMode { host.schedule() }
        else if isMarkdown {
            web?.evaluateJavaScript("setEditing(\(enabled))") { [weak self, weak web] _, error in
                guard let self, let web, self.web === web, error != nil else { return }
                self.installSource()
            }
        }
        needsLayout = true
        updateStatus()
        if presented && focus { window?.makeFirstResponder(responder) }
    }

    @objc func toggleMode() {
        guard supportsPreview else { return }
        onFocus?()
        if sourceMode {
            afterWebInput { pane in pane.showPreview(focus: pane.ownsFocus?() != false) }
        } else {
            showSource()
            if presented { window?.makeFirstResponder(responder) }
        }
    }

    private func showPreview(focus: Bool) {
        guard sourceMode else { return }
        host.hide(self, discard: true)
        sourceMode = false
        if presented {
            loadEditor()
            if focus { window?.makeFirstResponder(responder) }
        }
    }

    func prepareInputChannel() -> FileEditorInput.Channel? {
        if sourceMode && editing { host.retryRecoveryIfNeeded(self) }
        return inputChannel
    }

    var draftIsCurrent: Bool { !sourceMode || host.draftIsCurrent(self) }

    var inputChannel: FileEditorInput.Channel? {
        guard !closed, editing else { return nil }
        if sourceMode { return host.inputChannel(for: self) }
        guard isMarkdown, ready, let web else { return nil }
        return .init(view: web, name: "nomoo")
    }

    private func afterWebInput(_ action: @escaping (DocumentPane) -> Void) {
        FileEditorInput.drain([self]) { [weak self] ok in
            guard let self, !closed else { return }
            guard ok else { FileEditorInput.reportFailure(in: window); return }
            action(self)
        }
    }

    func showSource(line: Int? = nil) {
        // File links and navigation can arrive before Milkdown's last input message.
        // Keep the latest destination if two jumps queue for the same preview.
        if let line {
            pendingOffset = nil
            pendingLine = line
            codeOffset = nil
            codeLine = line
        }
        if !sourceMode && isMarkdown && editing && ready {
            afterWebInput { $0.installSource() }
        } else {
            installSource(focus: line != nil)
        }
    }

    private func installSource(focus: Bool = false) {
        let focused = web.map { window?.firstResponder === $0 } ?? false
        releaseEditor()
        sourceMode = true
        if presented {
            host.present(self)
            host.schedule()
            if focused || focus { window?.makeFirstResponder(responder) }
        }
        updateStatus()
    }

    func closeDocument() {
        guard !closed else { return }
        closed = true
        presented = false
        host.hide(self, discard: true)
        releaseEditor()
    }

    func setPresented(_ visible: Bool) {
        guard !closed, presented != visible else { return }
        presented = visible
        // Defer Launch Services and application icon lookup for dormant files.
        if visible && external.file == nil { external.file = document.url }
        if sourceMode {
            if visible { host.present(self) } else { host.hide(self) }
            return
        }
        if visible {
            releaseWork?.cancel()
            releaseWork = nil
            if web == nil { loadEditor() }
        } else if web != nil && releaseWork == nil {
            // Brief switches can reuse the current preview.
            let work = DispatchWorkItem { [weak self] in
                self?.releaseHiddenPreview()
            }
            releaseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
    }

    private func releaseHiddenPreview() {
        guard !presented, let work = releaseWork, let web else { return }
        guard isMarkdown, editing, ready else {
            releaseEditor()
            reclaimIfUnused()
            return
        }
        inputChannel?.acknowledge { [weak self, weak web] ok in
            guard let self, let web, self.web === web, self.releaseWork === work, !self.presented else { return }
            guard ok else { self.releaseWork = nil; return }
            self.releaseEditor()
            self.reclaimIfUnused()
        }
    }

    private func releaseEditor() {
        releaseWork?.cancel()
        releaseWork = nil
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "nomoo")
        web?.navigationDelegate = nil
        web?.stopLoading()
        web?.removeFromSuperview()
        web = nil
        ready = false
    }

    private func loadEditor() {
        let config = WKWebViewConfiguration()
        let load: (WKWebView) -> Void
        if isHTML {
            // Untrusted HTML never shares the Markdown bridge or its storage.
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let html = """
            <!doctype html><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:">
            <meta name="color-scheme" content="light dark">
            <style>html, body { background: transparent !important }</style>
            \(draft)
            """
            load = { $0.loadHTMLString(html, baseURL: nil) }
        } else {
            guard let page = Self.markdownPage else { installSource(); return }
            // Let WebKit load the immutable editor without decoding a copy
            // on the main thread for every preview. Grant only this file.
            load = { $0.loadFileURL(page, allowingReadAccessTo: page) }
            FileEditorInput.observeComposition(in: config)
            config.websiteDataStore = Self.session ?? .nonPersistent()
            Self.session = config.websiteDataStore
            config.userContentController.addScriptMessageHandler(Bridge(self), contentWorld: .page, name: "nomoo")
        }
        let editor = DocumentWebView(frame: editorBounds, configuration: config)
        editor.onFocus = onFocus
        editor.setValue(false, forKey: "drawsBackground")
        editor.navigationDelegate = self
        web = editor
        addSubview(editor)
        needsLayout = true
        updateStatus()
        load(editor)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.navigationType == .other, let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        let permitted = isHTML ? url.absoluteString == "about:blank" : url == Self.markdownPage
        decisionHandler(permitted && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web else { return }
        stylePreview(webView)
        if isHTML {
            ready = true
            updateStatus()
            return
        }
        webView.callAsyncJavaScript("return await start(text, editable, y, cursor)", arguments: [
            "text": draft, "editable": editing, "y": scrollY, "cursor": cursor
        ], in: nil, in: .page) { [weak self, weak webView] result in
            guard let self, let webView, webView === self.web else { return }
            if case .failure = result { self.installSource(); return }
            self.ready = true
            self.jumpInPreview()
            self.updateStatus()
            if self.window?.firstResponder === webView { webView.evaluateJavaScript("focusEditor()") }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === web { installSource() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === web { installSource() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === web { installSource() }
    }

    @MainActor private final class Bridge: NSObject, WKScriptMessageHandlerWithReply {
        weak var owner: DocumentPane?
        init(_ owner: DocumentPane) { self.owner = owner }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            var reply: [String: Int]?
            defer { replyHandler(reply, nil) }
            guard let owner, message.webView === owner.web, message.frameInfo.isMainFrame,
                  let data = message.body as? [String: Any] else { return }
            if let text = data["draft"] as? String, owner.editing {
                if owner.draft != text, let offset = data["edited"] as? Int { owner.onEditLocation?(offset,false) }
                owner.receiveDraft(text)
            }
            if let y = data["y"] as? Double { owner.scrollY = y }
            if let cursor = data["cursor"] as? Int { owner.cursor = cursor }
            guard owner.presented else { return }
            if data["focus"] != nil { owner.onFocus?() }
            if let query = data["resolve"] as? [String: Any] {
                let link: String
                let range: NSRange
                if let href = query["link"] as? String {
                    link = href
                    range = NSRange(location: 0, length: 0)
                } else if let text = query["text"] as? String, let offset = query["offset"] as? Int,
                          let match = ReferenceFinder(owner.document.url.deletingLastPathComponent()).match(in: text, at: offset) {
                    (link, range) = match
                } else { return }
                let directory = owner.document.url.deletingLastPathComponent()
                guard FileReference.destination(link, relativeTo: directory) != nil else { return }
                reply = ["start": range.location, "end": NSMaxRange(range)]
                if data["open"] as? Bool == true { owner.openReference?(link, data["external"] as? Bool == true) }
            }
        }
    }

    @objc func saveAction() {
        guard editing else { return }
        onFocus?()
        FileEditorInput.synchronize([self]) { [weak self] ok in
            guard let self, !closed else { return }
            guard ok else { FileEditorInput.reportFailure(in: window); return }
            save { _ in }
        }
    }

    func afterSave(_ completion: @escaping (Bool) -> Void) {
        if isSaving { saveCallbacks.append(completion) }
        else { completion(true) }
    }

    // Call after the input bridge has acknowledged pending edits. Keep at most
    // one additional snapshot, and only if the user explicitly saves again.
    func save(_ completion: @escaping (Bool) -> Void) {
        guard !closed else { completion(false); return }
        if isSaving {
            queuedDraft = draft
            saveCallbacks.append(completion)
            return
        }
        guard dirty else { completion(true); return }
        saveCallbacks = [completion]
        updateStatus()
        write(draft)
    }

    private func chooseConflictName(reply: @escaping (String?) -> Void) {
        if let onConflict { onConflict(document, reply); return }
        guard let panel = window, panel.attachedSheet == nil else { reply(nil); return }
        let stem = document.url.deletingPathExtension().lastPathComponent
        let ext = document.url.pathExtension
        let filename = NSTextField(string: stem + " copy" + (ext.isEmpty ? "" : ".\(ext)"))
        filename.frame.size = NSSize(width: 280, height: 24)

        let alert = NomooAlert()
        alert.messageText = localized("The file changed on disk.")
        alert.informativeText = localized("Choose a new filename to save your edits in the same folder. The original file will be kept.")
        alert.accessoryView = filename
        alert.addCancelButton("Keep Editing")
        alert.addButton(withTitle: localized("Save as New File"))
        alert.window.initialFirstResponder = filename
        alert.beginSheetModal(for: panel) { [weak self, weak panel] response in
            guard let panel, self?.window === panel, response == .alertSecondButtonReturn else {
                reply(nil)
                return
            }
            reply(filename.stringValue)
        }
    }

    private func write(_ snapshot: String, copyName: String? = nil) {
        document.writeSnapshot(snapshot, copyName: copyName) { [self] result in
            guard !closed else { finishSave(false); return }
            switch result {
            case .success(let saved):
                // Advance the baseline without replacing the live draft. A
                // queued ⌘S already acknowledged its input, so a later IME
                // composition must not cancel that write.
                document = saved
                dirty = saved.isDirty(draft)
                if copyName != nil {
                    pendingCopyURL = nil
                    external.file = saved.url
                    onSavedCopy?(saved)
                }
                if writeQueuedDraft() { return }
                // Done, close and external open still require the final input
                // barrier. Another explicit save may arrive during this wait.
                FileEditorInput.synchronize([self]) { [self] ok in
                    guard !closed else { finishSave(false); return }
                    if writeQueuedDraft() { return }
                    finishSave(ok && !dirty)
                }
            case .failure(FileDocument.OpenError.changed) where copyName == nil:
                chooseConflictName { [self] name in
                    guard let name, !closed else { finishSave(false); return }
                    FileEditorInput.synchronize([self]) { [self] ok in
                        let candidate = queuedDraft ?? snapshot
                        guard ok, !closed, draft.utf8.elementsEqual(candidate.utf8) else {
                            finishSave(false)
                            return
                        }
                        let url = document.url.deletingLastPathComponent().appendingPathComponent(name)
                        guard canSaveCopy?(url) != false else {
                            reportSaveError(FileDocument.OpenError.copyNeedsNewPath)
                            return
                        }
                        pendingCopyURL = url
                        queuedDraft = nil
                        write(candidate, copyName: name)
                    }
                }
            case .failure(let error):
                reportSaveError(error)
            }
        }
    }

    private func reportSaveError(_ error: Error) {
        let alert = NomooAlert.reporting(error)
        if let window, window.attachedSheet == nil {
            alert.beginSheetModal(for: window) { [self] _ in finishSave(false) }
        } else {
            alert.runModal()
            finishSave(false)
        }
    }

    private func writeQueuedDraft() -> Bool {
        guard let next = queuedDraft else { return false }
        queuedDraft = nil
        guard document.isDirty(next) else { return false }
        write(next)
        return true
    }

    private func finishSave(_ saved: Bool) {
        let callbacks = saveCallbacks
        saveCallbacks.removeAll()
        pendingCopyURL = nil
        queuedDraft = nil
        if !closed { updateStatus() }
        for callback in callbacks { callback(saved) }
        if reclaimAfterSave {
            reclaimAfterSave = false
            reclaimIfUnused()
        }
    }

    func allowClose(in owner: NSWindow? = nil, _ completion: @escaping (Bool) -> Void) {
        guard !closed else { completion(false); return }
        if isSaving { afterSave(completion); return }
        guard dirty else { completion(true); return }
        let reviewed = draft
        let alert = NomooAlert()
        alert.messageText = localized("Save changes to “%@”?", document.url.lastPathComponent)
        alert.informativeText = localized(owner == nil ? "Your changes will be lost if you don’t save them."
                                                       : "Unsaved edits will be lost if you discard them.")
        alert.addButton(withTitle: localized("Save"))
        alert.addCancelButton("Cancel")
        alert.addButton(withTitle: localized(owner == nil ? "Don’t Save" : "Discard"))
        func respond(_ choice: NSApplication.ModalResponse) {
            guard choice == .alertFirstButtonReturn || choice == .alertThirdButtonReturn else {
                completion(false)
                return
            }
            FileEditorInput.drain([self]) { [self] ok in
                guard ok, !closed, reviewed.utf8.elementsEqual(draft.utf8) else { completion(false); return }
                if choice == .alertFirstButtonReturn { save(completion) }
                else { completion(true) }
            }
        }
        if let owner { alert.beginSheetModal(for: owner, completionHandler: respond) }
        else { respond(alert.runModal()) }
    }

    func collectHeadings() {
        headings.removeAll()
        var options = AttributedString.MarkdownParsingOptions()
        options.appliesSourcePositionAttributes = true
        guard let parsed = try? AttributedString(markdown: draft, options: options) else { return }
        var lastID: Int?
        for run in parsed.runs {
            guard let component = run.presentationIntent?.components.first,
                  case .header(let level) = component.kind,
                  let line = run.markdownSourcePosition?.startLine else { continue }
            let title = String(parsed[run.range].characters)
            if lastID == component.identity { headings[headings.count - 1].title += title }
            else { headings.append((title, level, line)) }
            lastID = component.identity
        }
    }

    @objc func showOutline() {
        onFocus?()
        if let web, ready {
            web.evaluateJavaScript("outline()") { [weak self, weak web] value, _ in
                guard let self, let web, self.web === web, self.presented,
                      let rows = value as? [[String: Any]] else { return }
                self.headings = rows.map { ($0["title"] as? String ?? "", $0["level"] as? Int ?? 1, 0) }
                self.showMenu(current: rows.lastIndex { $0["above"] as? Bool == true })
            }
        } else {
            collectHeadings()
            let line = pendingLine ?? codeLine
            showMenu(current: headings.lastIndex { $0.line <= line })
        }
    }

    private func showMenu(current: Int?) {
        let menu = NSMenu()
        if headings.isEmpty { menu.addItem(withTitle: localized("No Headings"), action: nil, keyEquivalent: "") }
        for (index, heading) in headings.enumerated() {
            let item = menu.addItem(withTitle: heading.title, action: #selector(jump(_:)), keyEquivalent: "")
            item.indentationLevel = heading.level - 1
            item.state = index == current ? .on : .off
            item.tag = index
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: outline.bounds.minY), in: outline)
    }

    @objc private func jump(_ item: NSMenuItem) { jumpToHeading(item.tag) }

    func jumpToHeading(_ index: Int) {
        guard headings.indices.contains(index) else { return }
        if sourceMode { showSource(line: headings[index].line) }
        else { web?.evaluateJavaScript("jump(\(index))") }
    }
}

private final class DocumentWebView: WKWebView {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }
}

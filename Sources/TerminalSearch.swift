import AppKit
import GhosttyKit

// Match and scroll on Ghostty's search thread. The overlay owns no copy of
// scrollback and lives only while this terminal is being searched.
@MainActor
final class TerminalSearchBar: NSVisualEffectView, NSSearchFieldDelegate {
    private weak var terminal: TerminalView?
    let field = NSSearchField()
    private let counter = NSTextField(labelWithString: "")
    private let next = NSButton()
    private let previous = NSButton()
    private let close = NSButton()
    private var pending: DispatchWorkItem?
    private var submitted = ""
    private var initialDirection: String?
    private(set) var total: Int?
    private(set) var selected: Int?

    init(in terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.maximumRecents = 0
        counter.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        counter.textColor = .secondaryLabelColor
        counter.alignment = .center
        addSubview(field)
        addSubview(counter)
        for (button, symbol) in [(next, "chevron.up"), (previous, "chevron.down"), (close, "xmark")] {
            button.isBordered = false
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(press(_:))
            addSubview(button)
        }
        refreshLabels()
        updateCount()
    }

    required init?(coder: NSCoder) { nil }

    func refreshLabels() {
        let title = localized("Find in Terminal")
        field.placeholderString = title
        field.setAccessibilityLabel(title)
        field.toolTip = NomooShortcuts.tooltip(title, "find")
        next.setAccessibilityLabel(localized("Find Next"))
        previous.setAccessibilityLabel(localized("Find Previous"))
        close.setAccessibilityLabel(localized("Close"))
        next.toolTip = NomooShortcuts.tooltip(localized("Find Next"), "findNext", fixed: ["↩"])
        previous.toolTip = NomooShortcuts.tooltip(localized("Find Previous"), "findPrevious", fixed: ["⇧↩"])
        close.toolTip = NomooShortcuts.tooltip(localized("Close"), fixed: ["Esc"])
    }

    func place(in bounds: NSRect) {
        let margin: CGFloat = bounds.width < 200 ? 2 : 8
        let width = min(360, max(0, bounds.width - 2 * margin))
        let height = min(max(0, bounds.height - 2 * margin), width < 245 ? 64 : 38)
        frame = NSRect(x: bounds.maxX - width - margin, y: bounds.maxY - height - margin, width: width, height: height)
    }

    override func layout() {
        super.layout()
        let wide = bounds.height < 62
        let width = bounds.width
        let buttonWidth = min(25, max(0, width / 5))
        let controls = width - 6 - 3 * buttonWidth
        let countWidth = min(max(0, wide ? width - 180 : controls - 4), max(46, counter.intrinsicContentSize.width + 6))
        field.frame = NSRect(x: 7, y: max(0, bounds.height - 31), width: max(0, (wide ? controls - countWidth : width) - 14), height: 24)
        counter.frame = NSRect(x: max(0, controls - countWidth), y: 10, width: countWidth, height: 16)
        for (index, button) in [next, previous, close].enumerated() {
            button.frame = NSRect(x: max(0, controls) + CGFloat(index) * buttonWidth, y: 6, width: buttonWidth, height: 24)
        }
    }

    var hasInput: Bool {
        guard let editor = field.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    func focus(needle: String?) {
        if let needle, !needle.isEmpty, needle != field.stringValue {
            field.stringValue = needle
            submit()
        }
        field.selectText(nil)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        pending?.cancel()
        pending = nil
        guard !field.stringValue.isEmpty else { submit(); return }
        let work = DispatchWorkItem { [weak self] in self?.submit() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (field.stringValue.utf8.count < 3 ? 0.18 : 0.055), execute: work)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            navigate(previous: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
        case #selector(NSResponder.cancelOperation(_:)):
            terminal?.dismissSearch(restoreFocus: true)
        default: return false
        }
        return true
    }

    @objc private func press(_ sender: NSButton) {
        if sender === close { terminal?.dismissSearch(restoreFocus: true) }
        else { navigate(previous: sender === previous) }
    }

    func navigate(previous: Bool) {
        let direction = previous ? "previous" : "next"
        if pending != nil {
            submit(direction: direction)
        } else if total == nil {
            initialDirection = direction
        } else if total != 0 {
            terminal?.action("navigate_search:" + direction)
        }
    }

    private func submit(direction: String = "next") {
        pending?.cancel()
        pending = nil
        let text = field.stringValue
        // Ghostty treats ASCII case-only changes as an unchanged query and
        // does not send another total. Preserve the current count in that case.
        func folded(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
        guard !submitted.utf8.elementsEqual(text.utf8, by: { folded($0) == folded($1) }) else { return }
        submitted = text
        total = nil
        selected = nil
        initialDirection = text.isEmpty ? nil : direction
        updateCount()
        terminal?.action("search:" + text)
    }

    func update(total value: Int) {
        guard !submitted.isEmpty else { return }
        total = value >= 0 ? value : nil
        if value <= 0 { selected = nil }
        updateCount()
        guard value > 0, initialDirection != nil else { return }
        // Avoid calling back into the surface on Ghostty's action stack.
        DispatchQueue.main.async { [weak self] in
            guard let self, let direction = initialDirection, (total ?? 0) > 0, pending == nil else { return }
            initialDirection = nil
            if selected == nil { terminal?.action("navigate_search:" + direction) }
        }
    }

    func update(selected index: Int) {
        guard !submitted.isEmpty else { return }
        selected = index >= 0 ? index : nil
        updateCount()
    }

    private func updateCount() {
        next.isEnabled = (total ?? 0) > 0
        previous.isEnabled = next.isEnabled
        if let total {
            counter.stringValue = total == 0 ? "0" : (selected.map { String($0 + 1) } ?? "–") + "/" + String(total)
        } else {
            counter.stringValue = submitted.isEmpty ? "" : "…"
        }
        needsLayout = true
    }

    func detach() {
        pending?.cancel()
        pending = nil
        terminal = nil
        removeFromSuperview()
    }
}

extension TerminalView {
    func showSearch(_ needle: String? = nil) {
        guard surface != nil, !isClosing, !isHiddenOrHasHiddenAncestor, let window,
              window.attachedSheet == nil, !hasMarkedText() else { return }
        let bar = searchBar ?? TerminalSearchBar(in: self)
        if searchBar == nil {
            searchBar = bar
            addSubview(bar)
            bar.place(in: bounds)
        }
        let selected = needle ?? selectionText()
        let seed = selected.flatMap { $0.utf8.count <= 1024 && !$0.contains(where: \.isNewline) ? $0 : nil }
        bar.focus(needle: seed)
    }

    func dismissSearch(restoreFocus: Bool = false, stopEngine: Bool = true) {
        guard let bar = searchBar else { return }
        searchBar = nil
        if restoreFocus, window?.attachedSheet == nil, !isHiddenOrHasHiddenAncestor {
            window?.makeFirstResponder(self)
        }
        bar.detach()
        if stopEngine { action("end_search") }
    }
}

extension WorkspaceWindow {
    func canFindInTerminal(_ id: String) -> Bool {
        guard id == "find" || id == "findNext" || id == "findPrevious",
              !shutdownPending, window.attachedSheet == nil, NSApp.modalWindow == nil,
              let terminal = activeTerminal, !terminal.isClosing, terminal.surface != nil,
              window.firstResponder === terminal || terminal.searchBar?.hasInput == true,
              (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return false }
        return id == "find" || terminal.searchBar != nil
    }

    @discardableResult
    func findInTerminal(_ id: String) -> Bool {
        guard canFindInTerminal(id), let terminal = activeTerminal else { return false }
        if id == "find" { terminal.showSearch() }
        else { terminal.searchBar?.navigate(previous: id == "findPrevious") }
        return true
    }

    func handleTerminalFind(_ event: NSEvent, action: String?) -> Bool {
        guard event.keyCode == 53 || action == "find" || action == "findNext" || action == "findPrevious",
              window.isKeyWindow, let terminal = activeTerminal else { return false }
        if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty,
           terminal.searchBar != nil, canFindInTerminal("find") {
            terminal.dismissSearch(restoreFocus: true)
            return true
        }
        guard let id = action, canFindInTerminal(id) else { return false }
        if window.firstResponder === terminal, terminal.hasBinding(event) {
            terminal.keyDown(with: event)
            return true
        }
        return findInTerminal(id)
    }
}

extension TerminalView {
    // Total and selected are reported on the app tick for this specific
    // surface. Explicit user bindings can also open or close the search UI.
    func handleSearchAction(_ action: ghostty_action_s) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_START_SEARCH:
            let needle = action.action.start_search.needle.map { String(cString: $0) }
            DispatchQueue.main.async { [weak self] in
                guard let self, window?.firstResponder === self else { return }
                showSearch(needle)
            }
        case GHOSTTY_ACTION_END_SEARCH:
            guard let bar = searchBar else { return true }
            DispatchQueue.main.async { [weak self, weak bar] in
                guard let self, let bar, searchBar === bar else { return }
                dismissSearch(restoreFocus: bar.hasInput, stopEngine: false)
            }
        case GHOSTTY_ACTION_SEARCH_TOTAL:
            searchBar?.update(total: action.action.search_total.total)
        case GHOSTTY_ACTION_SEARCH_SELECTED:
            searchBar?.update(selected: action.action.search_selected.selected)
        case GHOSTTY_ACTION_SELECTION_CHANGED:
            if NSWorkspace.shared.isVoiceOverEnabled {
                DispatchQueue.main.async { [weak self] in
                    guard let self, surface != nil, !isHiddenOrHasHiddenAncestor else { return }
                    NSAccessibility.post(element: self, notification: .selectedTextChanged)
                }
            }
        default: return false
        }
        return true
    }

    // AX clients request UTF-16 ranges. Bound both ends to the viewport:
    // a scrolled-back terminal must not flatten all rows to the live prompt.
    func viewportText() -> String {
        let end = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
        return snapshot(from: GHOSTTY_POINT_VIEWPORT, through: end) ?? ""
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { localized("Terminal") }
    override func accessibilityValue() -> Any? { viewportText() }
    override func accessibilityNumberOfCharacters() -> Int { viewportText().utf16.count }
    override func accessibilityVisibleCharacterRange() -> NSRange {
        NSRange(location: 0, length: accessibilityNumberOfCharacters())
    }
    override func accessibilityString(for range: NSRange) -> String? {
        let text = viewportText()
        guard range.location >= 0, range.location <= text.utf16.count,
              range.length >= 0, range.length <= text.utf16.count - range.location,
              let indices = Range(range, in: text) else { return nil }
        return String(text[indices])
    }
    override func accessibilitySelectedText() -> String? { selectionText() }
    override func accessibilitySelectedTextRange() -> NSRange {
        let none = NSRange(location: NSNotFound, length: 0)
        guard let surface else { return none }
        let columns = UInt32(ghostty_surface_size(surface).columns)
        var selection = ghostty_text_s()
        guard columns > 0, ghostty_surface_read_selection(surface, &selection) else { return none }
        defer { ghostty_surface_free_text(surface, &selection) }
        guard selection.tl_px_y >= 0, let bytes = selection.text else { return none }
        // Cell offsets include wide glyphs and soft wraps. Read through the
        // inclusive end cell to disambiguate repeated text without guessing.
        let last = selection.offset_start + selection.offset_len
        let end = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
                                  x: last % columns, y: last / columns)
        guard let prefix = snapshot(from: GHOSTTY_POINT_VIEWPORT, through: end),
              selection.text_len <= prefix.utf8.count else { return none }
        let text = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(selection.text_len)), as: UTF8.self)
        guard !text.isEmpty, prefix.hasSuffix(text) else { return none }
        return NSRange(location: prefix.utf16.count - text.utf16.count, length: text.utf16.count)
    }
}

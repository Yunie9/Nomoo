import AppKit
import GhosttyKit

@MainActor
protocol ReferenceHover: AnyObject {
    func hoverReference(at point: NSPoint)
    func clearReferenceHover()
}

final class TerminalView: NSView, NSTextInputClient, ReferenceHover {
    var selectionPasteboard: NSPasteboard?
    var referenceDirectory: URL?
    var workspaceRoot: URL? {
        didSet { if oldValue != workspaceRoot { clearReferenceHover() } }
    }
    var titleChanged: (() -> Void)?
    private(set) var programTitle = ""
    private(set) var compactProgramTitle: String?
    private(set) var reportedDirectory: String?
    private(set) var folderTitle = ""
    private var pendingTitle: String?
    private var pendingDirectory: String?

    // Keep OSC updates out of Ghostty's callback stack. A burst of progress
    // titles only needs one UI delivery, independent of the last directory.
    func enqueueTitle(_ text: String, directory: Bool) {
        if !directory, let token = replayToken, text == token || text == token + "-failed" {
            replayToken = nil
            if text != token { historyReadFailure = CocoaError(.fileReadUnknown) }
            return
        }
        if directory && !text.hasPrefix("/") { return }
        let scheduled = pendingTitle != nil || pendingDirectory != nil
        if directory { pendingDirectory = text } else { pendingTitle = text }
        guard !scheduled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.surface != nil else { return }
            let title = self.pendingTitle, directory = self.pendingDirectory
            self.pendingTitle = nil
            self.pendingDirectory = nil
            if let title { self.receiveTitle(title, directory: false) }
            if let directory { self.receiveTitle(directory, directory: true) }
        }
    }

    func receiveTitle(_ value: String, directory: Bool) {
        let text = String(value.prefix(256)).components(separatedBy: .controlCharacters)
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if directory {
            guard text.hasPrefix("/") else { return }
            let folder = URL(fileURLWithPath: text, isDirectory: true).lastPathComponent
            guard text != reportedDirectory else { return }
            reportedDirectory = value.utf8.count <= 256 && text == value ? text : nil
            folderTitle = folder
        } else {
            guard text != programTitle else { return }
            programTitle = text
        }
        let folder = folderTitle.isEmpty ? referenceDirectory?.lastPathComponent ?? "" : folderTitle
        compactProgramTitle = TerminalTitle.local.compact(programTitle, folder: folder)
        titleChanged?()
    }
    private var underline: CAShapeLayer?
    private(set) var referenceRects: [NSRect] = []
    private var hoverTime: TimeInterval = 0
    private var missedCell: NSRect?
    private var lastHoverPoint: NSPoint?

    private(set) var surface: ghostty_surface_t?
    var inputBegan: (() -> Void)?
    var focusChanged: (() -> Void)?
    var closeRequested: ((Bool) -> Void)?
    var hoveredLink: String?
    private var handledReference = false
    var openFile: ((String, Bool) -> Void)?
    private var marked = ""
    private var markedSelection = NSRange(location: NSNotFound, length: 0)
    private var pointerTracking: NSTrackingArea?
    private var committed: String?
    private var interpreting = false
    private var engineVisible: Bool?
    private var engineFocused: Bool?
    private var presented = false
    private var geometry: CGSize = .zero
    private var resizeTimer: Timer?
    private var backingScale: CGFloat = 0
    private var displayID: UInt32?
    var searchBar: TerminalSearchBar?
    override var acceptsFirstResponder: Bool { true }

    private(set) var usesRestoreCommand = false
    private var replayToken: String?
    private var historyReadFailure: Error?
    var captureScreenPath: ((String) -> Void)?

    // Ghostty's text API drops cell styles. Intercept the synchronous path
    // callback for this surface only, without touching the system pasteboard.
    private func styledScreen() -> TerminalHistoryCapture? {
        #if !CMUX_GHOSTTYKIT
        var path: String?
        captureScreenPath = { path = $0 }
        action("write_screen_file:copy,vt")
        captureScreenPath = nil
        if let path { return .vt(URL(fileURLWithPath: path)) }
        #endif
        return nil
    }

    // A restored PTY can expose the login banner or a partial scrollback for
    // several frames. Keep the old file until Ghostty parses the final byte.
    func captureForCheckpoint() throws -> TerminalHistoryCapture? {
        if let historyReadFailure { throw historyReadFailure }
        guard replayToken == nil else { return nil }
        return styledScreen() ?? snapshot().map(TerminalHistoryCapture.plain)
    }

    func outputForCheckpoint() throws -> String? {
        guard let capture = try captureForCheckpoint() else { return nil }
        guard let output = capture.consume() ?? snapshot() else { throw CocoaError(.fileReadUnknown) }
        return output
    }

    func restoreCommand(from store: WorkspaceStore, id: UUID, shellCommand: String?) -> String? {
        let file: URL
        do {
            guard let saved = try store.restorableHistoryFile(id) else { return nil }
            file = saved
        } catch {
            historyReadFailure = error
            NSLog("Nomoo: cannot read terminal output. %@", error.localizedDescription)
            return nil
        }
        // OSC 2 is ordered with the text in the same PTY stream. Consume our
        // one-time title in enqueueTitle, before any UI title coalescing.
        let token = "nomoo-restored-" + UUID().uuidString
        replayToken = token
        usesRestoreCommand = true
        func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let shell = getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) } ?? "/bin/sh"
        let script = #"""
        set -o pipefail
        # Reconstruct only SGR styling. Never replay OSC, cursor motion or input requests.
        if LC_ALL=C /usr/bin/tr -d '\000-\010\013-\032\034-\037\177' < "$1" |
          LC_ALL=C /usr/bin/awk -F '\033' '
            {
              line = $1
              for (i = 2; i <= NF; i++) {
                if ($i ~ /^\[[0-9:;]*m/) line = line "\033"
                line = line $i
              }
              if (!started && line ~ /^Last login: .* on (ttys[0-9]+|console) *$/) next
              started = 1
              plain = line
              gsub(/\033\[[0-9:;]*m/, "", plain)
              # Hold blank padding and the boundary until real output follows.
              # Empty restarts replace the last divider instead of stacking it.
              if (plain ~ /^ *$/) { blanks++; next }
              if (plain == "────────────────────────" || plain == "────────  Nomoo · 新会话  ────────" ||
                  plain == "────────  Nomoo · New session  ────────" ||
                  plain ~ /^↺  (已恢复历史记录|History restored) · [0-9][0-9]:[0-9][0-9]$/) {
                blanks = 0
                pending = line
                next
              }
              if (pending != "") {
                print ""
                print pending
                pending = ""
              }
              while (blanks > 0) { print ""; blanks-- }
              print line
            }'
        then
          printf '\033[0m\n\033[2;3m↺  History restored · %s\033[0m\n\n\033]2;%s\007' "$(/bin/date +%H:%M)" "$2"
        else
          printf '\033[0m\n\033]2;%s-failed\007' "$2"
        fi
        shift 2
        exec -l "$@"
        """#
        return "/bin/bash --noprofile --norc -c \(quote(script)) nomoo \(quote(file.path)) \(quote(token)) "
            + (shellCommand ?? quote(shell))
    }

    private(set) var sessionID: UUID?
    var launch: TerminalLaunch?
    private(set) var lastLocalInput = -TimeInterval.infinity

    func start(engine: TerminalEngine, command: String? = nil, directory: URL? = nil,
               paneID: UUID? = nil, socketPath: String? = nil, split: Bool = false,
               zshDirectory: URL? = nil, context: TerminalContext? = nil) -> Bool {
        guard surface == nil, let app = engine.app else { return false }
        registerForDraggedTypes([.fileURL])
        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform.macos.nsview = Unmanaged.passUnretained(self).toOpaque()
        config.userdata = config.platform.macos.nsview
        config.scale_factor = Double(window?.backingScaleFactor ?? 1)
        config.wait_after_command = paneID == nil
        config.context = split ? GHOSTTY_SURFACE_CONTEXT_SPLIT : GHOSTTY_SURFACE_CONTEXT_TAB
        var variables = [("NOMOO_PANE_ID", paneID?.uuidString), ("NOMOO_SOCKET_PATH", socketPath)]
        if let launch { variables.append(("NOMOO_LAUNCH_DIRECTORY", launch.directory.path)) }
        sessionID = context?.session
        if let context { variables += context.environment.map { ($0.key, $0.value) } }
        if let zshDirectory {
            variables.append(("ZDOTDIR", zshDirectory.path))
            variables.append(("NOMOO_ORIGINAL_ZDOTDIR", ProcessInfo.processInfo.environment["ZDOTDIR"]))
        }
        if paneID != nil {
            let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
            let cli = helpers.appendingPathComponent("nomoo").path
            if FileManager.default.isExecutableFile(atPath: cli) {
                let inheritedPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
                variables.append(("PATH", helpers.path + ":" + inheritedPath))
                variables.append(("NOMOO_CLI_PATH", cli))
            } else if launch != nil { return false }
        }
        var allocated: [UnsafeMutablePointer<CChar>] = []
        defer { allocated.forEach { free($0) } }
        var env: [ghostty_env_var_s] = []
        for (key, value) in variables {
            guard let value else { continue }
            guard let keyPointer = strdup(key) else { return false }
            allocated.append(keyPointer)
            guard let valuePointer = strdup(value) else { return false }
            allocated.append(valuePointer)
            env.append(ghostty_env_var_s(key: UnsafePointer(keyPointer), value: UnsafePointer(valuePointer)))
        }
        surface = env.withUnsafeMutableBufferPointer { environment in
            config.env_vars = environment.baseAddress
            config.env_var_count = environment.count
            func create(_ executable: UnsafePointer<CChar>?) -> ghostty_surface_t? {
                config.command = executable
                guard let directory else { return ghostty_surface_new(app, &config) }
                return directory.path.withCString {
                    config.working_directory = $0
                    return ghostty_surface_new(app, &config)
                }
            }
            if let command { return command.withCString(create) }
            return create(nil)
        }
        updateGeometry()
        return surface != nil
    }

    var isClosing = false
    private var closingIndicator: NSProgressIndicator?

    func showClosingIndicator() {
        guard closingIndicator == nil else { return }
        let indicator = NSProgressIndicator(frame: NSRect(x: max(0, bounds.width - 26), y: 8, width: 16, height: 16))
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.autoresizingMask = [.minXMargin, .maxYMargin]
        indicator.toolTip = localized("Waiting for terminal tasks to exit")
        addSubview(indicator)
        indicator.startAnimation(nil)
        closingIndicator = indicator
    }

    func hideClosingIndicator() {
        closingIndicator?.stopAnimation(nil)
        closingIndicator?.removeFromSuperview()
        closingIndicator = nil
    }

    func interruptJob() {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.keycode = 8 // macOS C key
        key.unshifted_codepoint = 0x63 // c, required for enhanced keyboard protocols
        key.mods = GHOSTTY_MODS_CTRL
        key.action = GHOSTTY_ACTION_PRESS
        _ = ghostty_surface_key(surface, key)
        key.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, key)
    }

    func close() {
        dismissSearch()
        clearReferenceHover()
        hideClosingIndicator()
        resizeTimer?.invalidate()
        resizeTimer = nil
        pendingTitle = nil
        pendingDirectory = nil
        if let surface {
            ghostty_surface_set_focus(surface, false)
            ghostty_surface_set_occlusion(surface, false)
            ghostty_surface_free(surface)
            self.surface = nil
        }
        launch = nil
    }

    deinit { close() }

    private var foregroundIsZsh: Bool {
        guard let pid = foregroundPID else { return false }
        var name = [UInt8](repeating: 0, count: 64)
        let count = name.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        return count > 0 && name.prefix(Int(count)).elementsEqual("zsh".utf8)
    }

    func updateGeometry() {
        updateGeometry(settled: false)
    }

    private func updateGeometry(settled: Bool) {
        if settled {
            resizeTimer?.invalidate()
            resizeTimer = nil
        }
        guard let surface, let window else { return }
        let scale = window.backingScaleFactor
        let pixels = convertToBacking(bounds).size
        if pixels != geometry { clearReferenceHover() }
        let scaleChanged = scale != backingScale
        if scaleChanged {
            backingScale = scale
            ghostty_surface_set_content_scale(surface, scale, scale)
        }
        // Hidden tabs still get the final PTY size, without a resize for each
        // intermediate drag frame. Visible TUIs resize live; zsh needs a single
        // width change so it doesn't redraw its prompt over a reflowed copy.
        if !settled, !scaleChanged, geometry.width > 0, pixels != geometry,
           !presented || (pixels.width != geometry.width && (resizeTimer != nil || foregroundIsZsh)) {
            if let resizeTimer {
                resizeTimer.fireDate = Date(timeIntervalSinceNow: 0.11)
            } else {
                let timer = Timer(timeInterval: 0.11, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateGeometry(settled: true) }
                }
                resizeTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            resizeTimer?.invalidate()
            resizeTimer = nil
            if pixels != geometry, pixels.width >= 1, pixels.height >= 1 {
                geometry = pixels
                ghostty_surface_set_size(surface, UInt32(pixels.width), UInt32(pixels.height))
            }
        }
        if let display = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
           display.uint32Value != displayID {
            displayID = display.uint32Value
            ghostty_surface_set_display_id(surface, display.uint32Value)
        }
    }

    override func layout() {
        super.layout()
        searchBar?.place(in: bounds)
        updateGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateGeometry()
    }

    func setPresented(_ presented: Bool, focused: Bool) {
        if self.presented != presented {
            self.presented = presented
            if !presented {
                dismissSearch()
                clearReferenceHover()
            }
            else if resizeTimer != nil { updateGeometry(settled: true) }
        }
        if isHidden == presented { isHidden = !presented }
        guard let surface else { return }
        let visible = presented && window?.occlusionState.contains(.visible) == true
        if visible != engineVisible {
            engineVisible = visible
            ghostty_surface_set_occlusion(surface, visible)
        }
        setFocused(focused)
    }

    private func setFocused(_ focused: Bool) {
        if let surface, focused != engineFocused {
            engineFocused = focused
            ghostty_surface_set_focus(surface, focused)
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        setFocused(window?.isKeyWindow == true)
        focusChanged?()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        setFocused(false)
        return true
    }

    private func modifiers(_ event: NSEvent) -> ghostty_input_mods_e {
        var bits: UInt32 = 0
        for (flag, value) in [(NSEvent.ModifierFlags.shift, GHOSTTY_MODS_SHIFT),
            (.control, GHOSTTY_MODS_CTRL), (.option, GHOSTTY_MODS_ALT),
            (.command, GHOSTTY_MODS_SUPER), (.capsLock, GHOSTTY_MODS_CAPS)] {
            if event.modifierFlags.contains(flag) { bits |= value.rawValue }
        }
        if event.modifierFlags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 {
            bits |= GHOSTTY_MODS_ALT_RIGHT.rawValue
        }
        return ghostty_input_mods_e(rawValue: bits)
    }

    func hasBinding(_ event: NSEvent) -> Bool {
        guard let surface else { return false }
        var key = ghostty_input_key_s()
        key.action = GHOSTTY_ACTION_PRESS
        key.keycode = UInt32(event.keyCode)
        key.mods = modifiers(event)
        key.unshifted_codepoint = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        var flags = ghostty_binding_flags_e(rawValue:0)
        return ghostty_surface_key_is_binding(surface, key, &flags)
    }

    override func keyDown(with event: NSEvent) {
        lastLocalInput = ProcessInfo.processInfo.systemUptime
        inputBegan?()
        guard !isClosing else { return }
        if resizeTimer != nil { updateGeometry(settled: true) }
        let wasComposing = hasMarkedText()
        interpreting = true
        committed = nil
        // AppKit translates Option into composed characters before Ghostty
        // sees the key. Use the surface's policy while preserving physical mods.
        var input = event
        if let surface, event.modifierFlags.contains(.option),
           ghostty_surface_key_translation_mods(surface, modifiers(event)).rawValue & GHOSTTY_MODS_ALT.rawValue == 0 {
            let flags = event.modifierFlags.subtracting(.option)
            input = NSEvent.keyEvent(with: event.type, location: event.locationInWindow, modifierFlags: flags,
                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                characters: event.characters(byApplyingModifiers: flags) ?? event.charactersIgnoringModifiers ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
        }
        interpretKeyEvents([input])
        interpreting = false
        if wasComposing || hasMarkedText() {
            if let committed, !committed.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) {
                sendCommitted(committed)
                let keyCode = event.keyCode
                if [124, 125, 126].contains(keyCode) ||
                    (keyCode == 123 && !event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])) {
                    sendKey(event, action: GHOSTTY_ACTION_PRESS, text: nil)
                }
            }
            return
        }
        sendKey(event, action: event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS,
                text: committed)
        // Shells without OSC 7 can still report a local directory after cd.
        if (event.keyCode == 36 || event.keyCode == 76), titleChanged != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, let directory = self.workingDirectory else { return }
                self.receiveTitle(directory.path, directory: true)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        sendKey(event, action: GHOSTTY_ACTION_RELEASE, text: nil)
    }

    private func sendKey(_ event: NSEvent, action: ghostty_input_action_e, text: String?) {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(event.keyCode)
        key.mods = modifiers(event)
        if text != nil, !event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command) {
            key.consumed_mods = ghostty_input_mods_e(rawValue: ghostty_surface_key_translation_mods(surface, key.mods).rawValue &
                (GHOSTTY_MODS_SHIFT.rawValue | GHOSTTY_MODS_ALT.rawValue))
        }
        key.unshifted_codepoint = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        if let text, !text.isEmpty {
            text.withCString { key.text = $0; _ = ghostty_surface_key(surface, key) }
        } else {
            _ = ghostty_surface_key(surface, key)
        }
    }

    func sendLocalText(_ text: String) {
        lastLocalInput = ProcessInfo.processInfo.systemUptime
        inputBegan?()
        send(text)
    }

    func send(_ text: String) {
        guard !isClosing else { return }
        guard let surface, !text.isEmpty else { return }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
    }

    func submit() {
        guard !isClosing else { return }
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.action = GHOSTTY_ACTION_PRESS
        key.keycode = 36 // AppKit virtual key code for Return.
        _ = ghostty_surface_key(surface, key)
    }

    private func sendCommitted(_ text: String) {
        #if CMUX_GHOSTTYKIT
        guard let surface else { return }
        text.withCString { ghostty_surface_text_input(surface, $0, UInt(text.utf8.count)) }
        #else
        guard let surface, !text.isEmpty else { return }
        var key = ghostty_input_key_s()
        key.action = GHOSTTY_ACTION_PRESS
        key.keycode = 0
        text.withCString {
            key.text = $0
            _ = ghostty_surface_key(surface, key)
        }
        #endif
    }

    private func plainText(_ value: Any) -> String {
        (value as? NSAttributedString)?.string ?? (value as? String ?? "")
    }

    func insertText(_ value: Any, replacementRange: NSRange) {
        lastLocalInput = ProcessInfo.processInfo.systemUptime
        let text = plainText(value)
        unmarkText()
        if interpreting { committed = (committed ?? "") + text }
        else { sendCommitted(text) }
    }

    func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = plainText(value)
        guard !text.isEmpty else {
            unmarkText()
            return
        }
        marked = text
        let length = marked.utf16.count
        if selectedRange.location >= 0, selectedRange.location <= length,
           selectedRange.length >= 0, selectedRange.length <= length - selectedRange.location {
            markedSelection = selectedRange
        } else {
            markedSelection = NSRange(location: length, length: 0)
        }
        if let surface {
            marked.withCString { ghostty_surface_preedit(surface, $0, UInt(marked.utf8.count)) }
        }
    }

    func unmarkText() {
        guard !marked.isEmpty else { return }
        marked = ""
        markedSelection = NSRange(location: NSNotFound, length: 0)
        if let surface { ghostty_surface_preedit(surface, nil, 0) }
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { NSRange(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { markedSelection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let length = marked.utf16.count
        guard range.location >= 0, range.location < length, range.length >= 0 else { return nil }
        let clipped = NSRange(location: range.location, length: min(range.length, length - range.location))
        actualRange?.pointee = clipped
        return NSAttributedString(string: marked).attributedSubstring(from: clipped)
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    override func doCommand(by selector: Selector) {}

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface, let window else { return .zero }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let rect = NSRect(x: x, y: bounds.height - y, width: width, height: height)
        return window.convertToScreen(convert(rect, to: nil))
    }

    private func updateMouse(_ event: NSEvent, surface: ghostty_surface_t) {
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, modifiers(event))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                        .inVisibleRect], owner: self)
        pointerTracking = area
        addTrackingArea(area)
    }

    override func mouseMoved(with event: NSEvent) {
        if let surface { updateMouse(event, surface: surface) }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        clearReferenceHover()
        hoveredLink = nil
        if let surface { ghostty_surface_mouse_pos(surface, -1, -1, modifiers(event)) }
    }

    private func sendMouseButton(_ event: NSEvent, state: ghostty_input_mouse_state_e,
                                 button: ghostty_input_mouse_button_e) -> Bool {
        guard let surface else { return false }
        updateMouse(event, surface: surface)
        return ghostty_surface_mouse_button(surface, state, button, modifiers(event))
    }

    func clearReferenceHover() {
        missedCell = nil
        guard !referenceRects.isEmpty else { return }
        underline?.removeFromSuperlayer()
        referenceRects = []
        if let point = lastHoverPoint, let surface {
            // Release Ghostty's own URL highlight even when the pointer hasn't moved.
            ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, GHOSTTY_MODS_NONE)
        }
        lastHoverPoint = nil
        NSCursor.arrow.set()
    }

    func hoverReference(at point: NSPoint) {
        guard let surface else { return }
        lastHoverPoint = point
        let now = ProcessInfo.processInfo.systemUptime
        if now - hoverTime < 0.08, missedCell?.contains(point) == true { return }
        if now - hoverTime < 0.12, referenceRects.contains(where: { $0.contains(point) }) {
            NSCursor.pointingHand.set()
            return
        }
        ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, GHOSTTY_MODS_SUPER)
        hoverTime = now
        missedCell = nil
        guard let hit = reference(at: point, surface: surface) else {
            clearReferenceHover()
            // Skip duplicate motion events in this cell only. Clicks always revalidate.
            let size = ghostty_surface_size(surface)
            let scale = window?.backingScaleFactor ?? 1
            let w = CGFloat(size.cell_width_px) / scale, h = CGFloat(size.cell_height_px) / scale
            if w > 0, h > 0 {
                missedCell = NSRect(x: 8 + floor((point.x - 8) / w) * w,
                                    y: bounds.height - 8 - ceil((bounds.height - 8 - point.y) / h) * h,
                                    width: w, height: h)
            }
            return
        }
        if referenceRects != hit.rects {
            referenceRects = hit.rects
            let path = CGMutablePath()
            for rect in hit.rects {
                path.addRect(CGRect(x: rect.minX, y: rect.minY + 1, width: rect.width, height: 1))
            }
            let mark = underline ?? CAShapeLayer()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            mark.frame = bounds
            mark.path = path
            mark.fillColor = NSColor.white.withAlphaComponent(0.85).cgColor
            mark.zPosition = 10
            if mark.superlayer == nil { layer?.addSublayer(mark) }
            underline = mark
            CATransaction.commit()
        }
        NSCursor.pointingHand.set()
    }

    private func reference(at point: NSPoint, surface: ghostty_surface_t, includeSelection: Bool = false) -> (text: String, rects: [NSRect])? {
        let size = ghostty_surface_size(surface)
        let scale = window?.backingScaleFactor ?? 1
        let width = CGFloat(size.cell_width_px) / scale
        let height = CGFloat(size.cell_height_px) / scale
        // The bundled m0.ghostty fixes padding to 8 points on both axes.
        let x = point.x - 8, y = bounds.height - point.y - 8
        guard x >= 0, y >= 0, width > 0, height > 0 else { return nil }
        let column = Int(x / width), row = Int(y / height)
        let columns = Int(size.columns), rows = Int(size.rows)
        guard column < columns, row < rows else { return nil }
        if includeSelection {
            var selection = ghostty_text_s()
            if ghostty_surface_read_selection(surface, &selection) {
                defer { ghostty_surface_free_text(surface, &selection) }
                // Ghostty supplies inclusive viewport cell offsets, not string indices.
                let start = Int(selection.offset_start), cell = row * columns + column
                if selection.text_len <= 4096, selection.tl_px_y > 0,
                   cell >= start, cell <= start + Int(selection.offset_len),
                   let raw = decode(selection), FileReference.selectedReference(raw) != nil {
                    return (raw, [])
                }
            }
        }
        func read(_ first: Int, _ last: Int, _ from: Int, _ through: Int) -> String? {
            let start = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
                                        x: UInt32(from), y: UInt32(first))
            let end = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
                                      x: UInt32(through), y: UInt32(last))
            var text = ghostty_text_s()
            let selection = ghostty_selection_s(top_left: start, bottom_right: end, rectangle: false)
            guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
            defer { ghostty_surface_free_text(surface, &text) }
            return decode(text)
        }
        // Ghostty inserts a newline across hard breaks, but not soft wraps.
        func wraps(_ r: Int) -> Bool {
            guard let edge = read(r, r + 1, columns - 1, 0) else { return false }
            return !edge.contains(where: \.isNewline)
        }
        guard let directory = workingDirectory ?? referenceDirectory,
              let prefix = read(row, row, 0, column) else { return nil }
        let finder = ReferenceFinder(directory, workspaceRoot:workspaceRoot)
        var rowsRead = [Int: String]()
        func content(_ r: Int) -> String {
            if let cached = rowsRead[r] { return cached }
            let value = read(r, r, 0, columns - 1) ?? ""
            rowsRead[r] = value
            return value
        }
        // Preserve soft wraps verbatim. Hard continuations need indentation,
        // a TUI gutter or an explicit path separator at the break.
        let trim = CharacterSet(charactersIn: " \t│┃┆┊")
        func continuation(_ r: Int) -> Bool {
            let left = content(r).trimmingCharacters(in: trim)
            let right = content(r + 1)
            guard let end = left.last, let initial = right.first,
                  let next = right.trimmingCharacters(in: trim).first,
                  next.isLetter || next.isNumber || "._-/#".contains(next) else { return false }
            // A new boxed block after a complete filename is not its continuation.
            if "│┃┆┊".contains(initial), !content(r).hasPrefix(String(initial)),
               let tail = left.split(whereSeparator: \.isWhitespace).last,
               FileReference.isPartialPath(String(tail)) { return false }
            return end == "/" || (initial.isWhitespace || "│┃┆┊".contains(initial))
                && (left.contains("/") || left.contains(".") || right.contains("/") || right.contains("."))
        }
        var first = row, last = row
        var hard = Set<Int>()
        func connect(_ r: Int) -> Bool {
            if wraps(r) { return true }
            guard continuation(r) else { return false }
            hard.insert(r)
            return true
        }
        while first > 0 && last - first < 15 && connect(first - 1) { first -= 1 }
        while last + 1 < rows && last - first < 15 && connect(last) { last += 1 }
        // A TUI often breaks at every slash. Treat those boundaries as part
        // of the path, never as candidate endpoints for a shorter directory.
        func directoryBreak(_ r: Int) -> Bool {
            let left = content(r).trimmingCharacters(in: trim)
            guard left.hasSuffix("/"), !left.contains("://"),
                  let initial = content(r + 1).first,
                  initial.isWhitespace || "│┃┆┊".contains(initial) else { return false }
            return continuation(r)
        }
        // Do not resolve a truncated prefix or suffix at the scan limit.
        if last - first == 15 {
            if first > 0 && (wraps(first - 1) || directoryBreak(first - 1)) { return nil }
            if last + 1 < rows && (wraps(last) || directoryBreak(last)) { return nil }
        }
        let boundaries = hard.sorted().filter { !directoryBreak($0) || hoveredLink?.isEmpty == false }
        let starts = [first] + boundaries.map { $0 + 1 }
        let ends = boundaries + [last]
        var target: String?
        var highlights = [Int: NSRange]()
        var fallback: (String, [Int: NSRange])?
        func attempt(_ start: Int, _ end: Int) -> Bool {
            var line = "", position = -1
            var joins = [Int]()
            var offsets = [Int: (Int, Int, Int)]()
            for r in start...end {
                let raw = content(r)
                var part = raw[...]
                if r > start && hard.contains(r - 1) {
                    joins.append(line.utf16.count)
                    while let c = part.first, c.isWhitespace || "│┃┆┊".contains(c) { part.removeFirst() }
                }
                let skip = raw.utf16.count - part.utf16.count
                if r < end && hard.contains(r) {
                    while let c = part.last, c.isWhitespace || "│┃┆┊".contains(c) { part.removeLast() }
                }
                let base = line.utf16.count - skip
                if r == row { position = base + prefix.utf16.count - 1 }
                offsets[r] = (base, skip, part.utf16.count)
                line += part
            }
            let hit: ReferenceFinder.Hit
            let isSearch: Bool
            if let link = hoveredLink, !link.isEmpty, joins.isEmpty,
               let token = FileReference.match(in: line, at: position),
               FileReference.destination(link, relativeTo: directory) != nil {
                hit = (link, token.range)
                isSearch = false
            } else if let found = finder.match(in: line, at: position, spanning: joins) {
                hit = found
                isSearch = false
            } else if let candidate = ReferenceFinder.searchHit(in: line, at: position, spanning: joins) {
                hit = candidate
                isSearch = true
            } else { return false }
            var ranges = [Int: NSRange]()
            for (r, (base, skip, length)) in offsets {
                let range = NSRange(location: base + skip, length: length)
                let overlap = NSIntersectionRange(hit.range, range)
                if overlap.length > 0 {
                    ranges[r] = NSRange(location: overlap.location - base, length: overlap.length)
                }
            }
            if isSearch {
                // Keep searching for exact hits before offering a project search.
                if fallback == nil { fallback = (hit.text, ranges) }
                return false
            }
            highlights = ranges
            target = hit.text
            return true
        }
        // Prefer complete paths over a directory or basename on just one row.
        // Bound speculative combinations independently of the number of rows.
        // Reserve a final attempt for the logical line under the pointer.
        var attempts = 0
        search: for start in starts where start <= row {
            for end in ends.reversed() where end >= row {
                attempts += 1
                if attempts > 9 {
                    if let a = starts.last(where: { $0 <= row }), let b = ends.first(where: { $0 >= row }) {
                        _ = attempt(a, b)
                    }
                    break search
                }
                if attempt(start, end) { break search }
            }
        }
        if target == nil, let fallback {
            target = fallback.0
            highlights = fallback.1
        }
        guard let target else { return nil }
        var rects = [NSRect]()
        for r in first...last {
            if let overlap = highlights[r] {
                let part = content(r)
                func cells(_ count: Int) -> Int {
                    if count == 0 { return 0 }
                    if part.utf8.allSatisfy({ $0 < 128 }) { return count }
                    var low = 1, high = columns
                    while low < high {
                        let mid = (low + high) / 2
                        if (read(r, r, 0, mid - 1)?.utf16.count ?? 0) >= count { high = mid }
                        else { low = mid + 1 }
                    }
                    return low
                }
                let a = cells(overlap.location), b = cells(NSMaxRange(overlap))
                rects.append(NSRect(x: 8 + CGFloat(a) * width, y: bounds.height - 8 - CGFloat(r + 1) * height,
                                    width: CGFloat(b - a) * width, height: height))
            }
        }
        guard rects.contains(where: { $0.contains(point) }) else { return nil }
        return (target, rects)
    }

    override func mouseDown(with event: NSEvent) {
        inputBegan?()
        if resizeTimer != nil { updateGeometry(settled: true) }
        window?.makeFirstResponder(self)
        clearReferenceHover()
        handledReference = false
        if event.modifierFlags.contains(.command), let surface { updateMouse(event, surface: surface) }
        if event.modifierFlags.contains(.command), let surface, let openFile,
           let reference = reference(at: convert(event.locationInWindow, from: nil), surface: surface, includeSelection: true) {
            handledReference = true
            openFile(reference.text, event.modifierFlags.contains(.shift))
            return
        }
        _ = sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
    }

    override func mouseUp(with event: NSEvent) {
        if handledReference { handledReference = false; return }
        _ = sendMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
    }

    override func rightMouseDown(with event: NSEvent) {
        if !sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT) {
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        if !sendMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT) {
            super.rightMouseUp(with: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            _ = sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_MIDDLE)
        } else { super.otherMouseDown(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 {
            _ = sendMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_MIDDLE)
        } else { super.otherMouseUp(with: event) }
    }

    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        updateMouse(event, surface: surface)
        ghostty_surface_mouse_scroll(surface, event.scrollingDeltaX, event.scrollingDeltaY,
                                      event.hasPreciseScrollingDeltas ? 1 : 0)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let surface, !ghostty_surface_mouse_captured(surface), openFile != nil else { return nil }
        updateMouse(event, surface: surface)
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) || ghostty_surface_quicklook_word(surface, &text)
        else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let path = decode(text), !path.isEmpty else { return nil }
        let menu = NSMenu()
        let item = menu.addItem(withTitle: localized("Open File Reference"), action: #selector(openReference(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = path
        return menu
    }

    @objc private func openReference(_ sender: NSMenuItem) {
        if let text = sender.representedObject as? String { openFile?(text, false) }
    }

    @objc func copy(_ sender: Any?) {
        copySelection(to: .general)
    }

    override func selectAll(_ sender: Any?) {
        action("select_all")
    }

    func copySelection(to pasteboard: NSPasteboard) {
        if let value = selectionText() {
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
        }
    }

    func selectionText() -> String? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return decode(text)
    }

    @objc func paste(_ sender: Any?) {
        pasteContents(from: .general)
    }

    func pasteContents(from pasteboard: NSPasteboard) {
        guard !isClosing, let surface else { return }
        let text: String
        do {
            guard let value = try TerminalPaste.shared.text(from: pasteboard), !value.utf8.contains(0) else { return }
            text = value
        } catch {
            NSApp.presentError(error)
            return
        }
        // Configuration denies terminal-requested clipboard reads and writes.
        // Explicit multiline paste requires confirmation in the host.
        if text.contains(where: { $0.isNewline }) {
            let alert = NomooAlert()
            alert.messageText = localized("Paste multiple lines?")
            alert.addButton(withTitle: localized("Paste"))
            alert.addCancelButton("Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        guard self.surface == surface, !isClosing else { return }
        sendLocalText(text)
    }

    func action(_ value: String) {
        if let surface {
            value.withCString { _ = ghostty_surface_binding_action(surface, $0, UInt(value.utf8.count)) }
        }
    }

    var hasLiveSession: Bool {
        guard let surface else { return false }
        return !ghostty_surface_process_exited(surface)
    }

    var foregroundPID: pid_t? {
        guard let surface, let pid = pid_t(exactly: ghostty_surface_foreground_pid(surface)), pid > 0
        else { return nil }
        return pid
    }

    var workingDirectory: URL? {
        guard let pid = foregroundPID else { return nil }
        return workingDirectory(of:pid)
    }

    func workingDirectory(of pid: pid_t) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    var needsConfirmation: Bool {
        surface.map { ghostty_surface_needs_confirm_quit($0) } ?? false
    }

    func snapshot() -> String? { snapshot(from:GHOSTTY_POINT_SURFACE) }

    func snapshot(from origin: ghostty_point_tag_e, through end: ghostty_point_s = ghostty_point_s(
        tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0
    )) -> String? {
        guard let surface else { return nil }
        let start = ghostty_point_s(tag: origin, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        var text = ghostty_text_s()
        let selection = ghostty_selection_s(top_left: start, bottom_right: end, rectangle: false)
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return decode(text)
    }

    private func decode(_ text: ghostty_text_s) -> String? {
        guard let bytes = text.text else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), as: UTF8.self)
    }
}

/// A short-lived launch handoff, never part of the saved workspace.
/// The helper unlinks the argument file before starting the program.
final class TerminalLaunch {
    let directory: URL
    init(arguments: Data) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nomoo-launch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes:[.posixPermissions:0o700])
        do { try arguments.write(to: directory.appendingPathComponent("arguments"), options: .withoutOverwriting) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
}

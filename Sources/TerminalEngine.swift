import AppKit
import GhosttyKit

final class TerminalEngine {
    private(set) var app: ghostty_app_t?
    private let wakeups = DispatchSource.makeUserDataAddSource(queue: .main)

    private(set) var configError: String?
    private var baseConfig: ghostty_config_t?
    private var lastOverrides = ""
    private var light = false

    func useLightAppearance(_ value: Bool) {
        guard light != value, let app else { return }
        light = value
        guard updateTerminal(lastOverrides) else { light.toggle(); return }
        ghostty_app_set_color_scheme(app, value ? GHOSTTY_COLOR_SCHEME_LIGHT : GHOSTTY_COLOR_SCHEME_DARK)
    }

    // Nomoo defaults precede explicit user palette, theme and font settings.
    private static let lightDefaults = """
    background = #fafafa
    foreground = #17202a
    cursor-color = #125ca3
    palette = 0=#17202a
    palette = 1=#a62b24
    palette = 2=#176732
    palette = 3=#825900
    palette = 4=#154e9e
    palette = 5=#86367d
    palette = 6=#006674
    palette = 7=#545c64
    palette = 8=#5e6970
    palette = 9=#bc2c20
    palette = 10=#177637
    palette = 11=#976400
    palette = 12=#185cbd
    palette = 13=#a33695
    palette = 14=#007484
    palette = 15=#303940
    """ + "\n"

    // Clone the imported theme before finalization so resetting an override
    // restores it without retaining the temporary theme file or reading user configs.
    private func configured(_ overrides: String) -> ghostty_config_t? {
        configError = nil
        guard let baseConfig, let config = ghostty_config_clone(baseConfig) else { return nil }
        if light || !overrides.isEmpty {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nomoo-settings-\(UUID())")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                       attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: folder) }
                let file = folder.appendingPathComponent("terminal")
                // Selection copies are local gestures. Never grant a terminal
                // process permission to read/write the system clipboard via OSC.
                let source = (light ? Self.lightDefaults : "") + overrides + "\nclipboard-read = deny\nclipboard-write = deny\n"
                try Data(source.utf8).write(to: file, options: .withoutOverwriting)
                let before = ghostty_config_diagnostics_count(config)
                ghostty_config_load_file(config, file.path)
                if ghostty_config_diagnostics_count(config) > before {
                    if let message = ghostty_config_get_diagnostic(config, before).message {
                        configError = String(cString: message).replacingOccurrences(of: file.path, with: TerminalConfig.displayPath("ghostty.conf"))
                    }
                    ghostty_config_free(config)
                    return nil
                }
            } catch {
                configError = error.localizedDescription
                ghostty_config_free(config)
                return nil
            }
        }
        ghostty_config_finalize(config)
        return config
    }

    func updateTerminal(_ overrides: String) -> Bool {
        updateTerminal(overrides, beforeApply: {})
    }

    func updateTerminal(_ overrides: String, beforeApply: () throws -> Void) rethrows -> Bool {
        guard let app, let config = configured(overrides) else { return false }
        defer { ghostty_config_free(config) }
        try beforeApply()
        lastOverrides = overrides
        ghostty_app_update_config(app, config)
        return true
    }

    init?(configPath: String, appearancePath: String? = nil, overrides: String = "") {
        // Ghostty wakes the runtime for each enqueue, but a tick drains the
        // shared mailbox. Merge wakeups, not messages. Arrivals during a tick
        // schedule another delivery without a timer or cross-thread view access.
        wakeups.setEventHandler { [weak self] in
            guard let self, let app = self.app else { return }
            ghostty_app_tick(app)
        }
        wakeups.activate()
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == 0,
              let base = ghostty_config_new() else { return nil }
        baseConfig = base
        ghostty_config_load_file(base, configPath)
        if let appearancePath { ghostty_config_load_file(base, appearancePath) }
        let requested = configured(overrides)
        let error = configError
        guard let config = requested ?? configured("") else { return nil }
        configError = error
        if requested != nil { lastOverrides = overrides }
        defer { ghostty_config_free(config) }
        var runtime = ghostty_runtime_config_s()
        runtime.userdata = Unmanaged.passUnretained(self).toOpaque()
        runtime.wakeup_cb = { userdata in
            guard let userdata else { return }
            let engine = Unmanaged<TerminalEngine>.fromOpaque(userdata).takeUnretainedValue()
            engine.wakeups.add(data: 1)
        }
        runtime.action_cb = { _, target, action in
            guard Thread.isMainThread, target.tag == GHOSTTY_TARGET_SURFACE,
                  let data = ghostty_surface_userdata(target.target.surface) else { return false }
            switch action.tag {
            case GHOSTTY_ACTION_START_SEARCH, GHOSTTY_ACTION_END_SEARCH,
                 GHOSTTY_ACTION_SEARCH_TOTAL, GHOSTTY_ACTION_SEARCH_SELECTED, GHOSTTY_ACTION_SELECTION_CHANGED:
                return MainActor.assumeIsolated {
                    Unmanaged<TerminalView>.fromOpaque(data).takeUnretainedValue().handleSearchAction(action)
                }
            default: break
            }
            if action.tag == GHOSTTY_ACTION_SET_TITLE || action.tag == GHOSTTY_ACTION_SET_TAB_TITLE ||
                action.tag == GHOSTTY_ACTION_PWD {
                let directory = action.tag == GHOSTTY_ACTION_PWD
                let pointer = directory ? action.action.pwd.pwd :
                    (action.tag == GHOSTTY_ACTION_SET_TITLE ? action.action.set_title.title : action.action.set_tab_title.title)
                let text = pointer.map { String(cString: $0) } ?? ""
                MainActor.assumeIsolated {
                    let view = Unmanaged<TerminalView>.fromOpaque(data).takeUnretainedValue()
                    view.enqueueTitle(text, directory: directory)
                }
                return true
            }
            #if !CMUX_GHOSTTYKIT
            // An explicit surface command forces wait-after-command in GhosttyKit.
            if action.tag == GHOSTTY_ACTION_SHOW_CHILD_EXITED {
                return MainActor.assumeIsolated {
                    let view = Unmanaged<TerminalView>.fromOpaque(data).takeUnretainedValue()
                    guard view.usesRestoreCommand else { return false }
                    DispatchQueue.main.async { [weak view] in
                        guard let view, view.surface != nil else { return }
                        view.closeRequested?(false)
                    }
                    return true
                }
            }
            #endif
            guard action.tag == GHOSTTY_ACTION_MOUSE_OVER_LINK else { return false }
            let link = action.action.mouse_over_link
            let value = link.url.map { String(decoding: UnsafeRawBufferPointer(start: $0, count: link.len), as: UTF8.self) }
            MainActor.assumeIsolated {
                Unmanaged<TerminalView>.fromOpaque(data).takeUnretainedValue().hoveredLink = value
            }
            return true
        }
        #if CMUX_GHOSTTYKIT
        runtime.read_clipboard_cb = { _, _, _ in false }
        runtime.confirm_read_clipboard_cb = { _, _, _, _ in }
        #else
        runtime.read_clipboard_cb = { _, _, _, _, _, _ in GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
        runtime.confirm_read_clipboard_cb = { userdata, _, state, _ in
            guard let userdata,
                  let surface = Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue().surface
            else { return }
            ghostty_surface_deny_clipboard_request(surface, state)
        }
        #endif
        runtime.write_clipboard_cb = { userdata, location, contents, count, confirm in
            guard Thread.isMainThread, !confirm, location == GHOSTTY_CLIPBOARD_STANDARD,
                  let userdata, let contents else { return }
            for item in UnsafeBufferPointer(start: contents, count: count) {
                guard let mime = item.mime, String(cString: mime) == "text/plain", let bytes = item.data else { continue }
                #if CMUX_GHOSTTYKIT
                let text = String(cString: bytes)
                #else
                let text = String(decoding: UnsafeRawBufferPointer(start: bytes, count: item.len), as: UTF8.self)
                #endif
                guard !text.isEmpty else { return }
                MainActor.assumeIsolated {
                    let view = Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue()
                    if let capture = view.captureScreenPath {
                        capture(text)
                        return
                    }
                    let board = view.selectionPasteboard ?? .general
                    board.clearContents()
                    board.setString(text, forType: .string)
                }
                return
            }
        }
        runtime.close_surface_cb = { userdata, processAlive in
            guard let userdata else { return }
            let view = Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue()
            DispatchQueue.main.async { [weak view] in
                guard let view, view.surface != nil else { return }
                view.closeRequested?(processAlive)
            }
        }
        app = ghostty_app_new(&runtime, config)
        if app == nil { return nil }
    }

    func setApplicationFocused(_ focused: Bool) {
        if let app { ghostty_app_set_focus(app, focused) }
    }

    deinit {
        wakeups.cancel()
        if let app { ghostty_app_free(app) }
        if let baseConfig { ghostty_config_free(baseConfig) }
    }
}

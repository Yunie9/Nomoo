import AppKit
import Darwin

@main
@MainActor
private final class InputSmoke: NSObject, NSApplicationDelegate {
    private let report: URL
    private lazy var pasteboard = NSPasteboard.withUniqueName()
    private let latency: InputLatency?
    private var engine: TerminalEngine?
    private var window: NSWindow?
    private var terminal: TerminalView?
    private var results: [String] = []

    init(report: URL, measureLatency: Bool) {
        self.report = report
        latency = measureLatency ? InputLatency(report: report) : nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let config = Bundle.main.url(forResource: "m0", withExtension: "ghostty"),
              let engine = TerminalEngine(configPath: config.path) else { finish("engine startup") }
        self.engine = engine

        let frame = NSRect(x: 0, y: 0, width: 880, height: 540)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let terminal = TerminalView(frame: frame)
        if latency != nil { window.title = "Nomoo Input Loopback" }
        self.window = window
        self.terminal = terminal
        terminal.selectionPasteboard = pasteboard
        window.contentView = terminal
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let command: String
        if latency != nil {
            guard let executable = Bundle.main.executablePath else { finish("loopback helper binary unavailable") }
            command = InputLatency.helperCommand(executable)
        } else {
            command = "/bin/zsh -f -i"
        }
        guard terminal.start(engine: engine, command: command),
              window.makeFirstResponder(terminal) else { finish("terminal startup or focus") }
        terminal.setPresented(true, focused: window.isKeyWindow)
        if let latency {
            latency.start(window: window, terminal: terminal)
            return
        }
        wait("Shell startup", for: { terminal.foregroundPID != nil }) { self.checkFilePaste(terminal) }
    }

    private func checkFilePaste(_ terminal: TerminalView) {
        let paste = TerminalPaste.shared
        let files = ["/tmp/中文 folder", "/tmp/Sam's $HOME & file.png"].map { URL(fileURLWithPath: $0) }
        let items = files.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            item.setString("wrong display name", forType: .string)
            return item
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(items) else { finish("Finder clipboard fixture") }
        terminal.send("printf '%s\\n' ")
        terminal.pasteContents(from: pasteboard)
        terminal.send(" 'NOMOO_PASTE_END'")
        terminal.submit()
        wait("quoted paths into Shell", for: { self.hasOutput("NOMOO_PASTE_END") }) {
            guard files.allSatisfy({ self.hasOutput($0.path) }), paste.directory == nil else {
                self.finish("file paths changed or submitted early")
            }
            self.results.append("finder_paste=exact-argv,manual-return")
            do { try self.checkImagePaste(paste) }
            catch { self.finish("clipboard images: \(error)") }
            terminal.send("test -s ")
            terminal.pasteContents(from: self.pasteboard)
            terminal.send(" && print NOMOO_PNG_'OK'")
            terminal.submit()
            self.wait("temporary image path into Shell", for: { self.hasOutput("NOMOO_PNG_OK") }) {
                self.results.append("image_path_reaches_shell=true")
                self.checkClipboard(terminal)
            }
        }
    }

    private func checkImagePaste(_ paste: TerminalPaste) throws {
        pasteboard.clearContents()
        let invalid = NSPasteboardItem()
        invalid.setString("file:///tmp/unsafe%0Aname", forType: .fileURL)
        invalid.setString("must not paste", forType: .string)
        guard pasteboard.writeObjects([invalid]) else { finish("invalid path fixture") }
        do {
            _ = try paste.text(from: pasteboard)
            finish("unsafe file accepted")
        } catch TerminalPaste.PasteError.paths {}
        pasteboard.clearContents()
        pasteboard.setData(Data([0, 1, 2]), forType: .png)
        do {
            _ = try paste.text(from: pasteboard)
            finish("invalid image accepted")
        } catch TerminalPaste.PasteError.image {}
        guard paste.directory == nil else { finish("failed paste created temporary files") }
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let formats: [(NSPasteboard.PasteboardType, NSBitmapImageRep.FileType, String)] = [
            (.png, .png, "png"), (.init("public.jpeg"), .jpeg, "jpg"), (.tiff, .tiff, "png")
        ]
        var paths = Set<String>()
        for (type, format, suffix) in formats {
            pasteboard.clearContents()
            guard let bytes = image.representation(using: format, properties: [:]),
                  pasteboard.setData(bytes, forType: type), let quoted = try paste.text(from: pasteboard),
                  quoted.first == "'", quoted.last == "'" else { finish("clipboard image fixture") }
            let path = String(quoted.dropFirst().dropLast())
            guard paths.insert(path).inserted, path.hasSuffix("." + suffix),
                  let saved = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path))),
                  saved.pixelsWide == 2, saved.pixelsHigh == 2 else { finish("clipboard image output") }
        }
        guard let folder = paste.directory,
              try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700
            else { finish("private paste folder") }
        paste.clear()
        guard !FileManager.default.fileExists(atPath: folder.path) else { finish("paste cleanup") }
        results.append("image_paste=png,jpeg,tiff,private,cleanup,invalid-path-rejected")
    }

    private func checkClipboard(_ terminal: TerminalView) {
        pasteboard.clearContents()
        let cancelledText = "printf '%s\\n' NOMOO_CANCELLED_FIRST\nprintf '%s\\n' NOMOO_CANCELLED_SECOND"
        guard pasteboard.setString(cancelledText, forType: .string) else { finish("write multiline pasteboard fixture") }
        var confirmedPrompt = false
        let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
            MainActor.assumeIsolated {
                if NSApp.modalWindow != nil {
                    confirmedPrompt = true
                    timer.invalidate()
                    NSApp.stopModal(withCode: .alertSecondButtonReturn)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        terminal.pasteContents(from: pasteboard)
        timer.invalidate()
        guard confirmedPrompt else { finish("multiline paste confirmation") }

        pasteboard.clearContents()
        let command = "printf '%s\\n' NOMOO_PRIVATE_PASTEBOARD"
        guard pasteboard.setString(command, forType: .string) else { finish("write private pasteboard") }
        terminal.pasteContents(from: pasteboard)
        terminal.submit()
        wait("paste into Shell", for: { self.hasOutput("NOMOO_PRIVATE_PASTEBOARD") }) {
            guard terminal.snapshot()?.contains("NOMOO_CANCELLED_") == false else {
                self.finish("cancelled paste reached the terminal")
            }
            self.results.append("multiline_paste_cancellation_preserves_shell_input=true")
            self.pasteboard.clearContents()
            terminal.selectAll(nil)
            guard self.pasteboard.string(forType: .string)?.contains("NOMOO_PRIVATE_PASTEBOARD") == true,
                  self.engine?.updateTerminal("copy-on-select = none") == true else { self.finish("copy on select") }
            self.pasteboard.clearContents()
            terminal.selectAll(nil)
            guard self.pasteboard.string(forType: .string) == nil else { self.finish("copy on select disabled") }
            self.results.append("copy_on_select_toggle=true")
            terminal.copySelection(to: self.pasteboard)
            let copied = self.pasteboard.string(forType: .string)
            guard copied?.split(separator: "\n").contains("NOMOO_PRIVATE_PASTEBOARD") == true else {
                self.finish("copy terminal selection")
            }
            self.results.append("appkit_private_pasteboard_round_trip=true")
            terminal.send("bindkey -s '\\eb' 'print NOMOO_ALT_OK^M'; print NOMOO_ALT_READY")
            terminal.submit()
            self.wait("Alt fixture", for: { self.hasOutput("NOMOO_ALT_READY") }) {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: terminal.window!.windowNumber,
                    context: nil, characters: "∫", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)
                else { self.finish("Option event") }
                terminal.keyDown(with: event)
                self.wait("Option+B reaches zsh as ESC b", for: { self.hasOutput("NOMOO_ALT_OK") }) {
                    self.results.append("option_as_alt=true")
                    self.checkComposition(terminal)
                }
            }
        }
    }

    private func checkComposition(_ terminal: TerminalView) {
        let unspecified = NSRange(location: NSNotFound, length: 0)
        terminal.send("printf '%s\\n' '")
        terminal.setMarkedText("zhongwen", selectedRange: NSRange(location: 5, length: 3), replacementRange: unspecified)
        var actual = unspecified
        let proposed = NSRange(location: 5, length: 12)
        let substring = terminal.attributedSubstring(forProposedRange: proposed, actualRange: &actual)
        guard terminal.hasMarkedText(), terminal.markedRange() == NSRange(location: 0, length: 8),
              terminal.selectedRange() == NSRange(location: 5, length: 3),
              substring?.string == "wen", actual == NSRange(location: 5, length: 3),
              let window else { finish("marked text ranges") }
        let anchor = terminal.firstRect(forCharacterRange: terminal.selectedRange(), actualRange: nil)
        let screenBounds = window.convertToScreen(terminal.convert(terminal.bounds, to: nil))
        guard anchor.origin.x.isFinite, anchor.origin.y.isFinite,
              screenBounds.insetBy(dx: -2, dy: -2).contains(anchor.origin) else { finish("IME anchor outside terminal") }

        terminal.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: unspecified)
        guard !terminal.hasMarkedText(), terminal.selectedRange() == unspecified else { finish("cancel marked text") }

        terminal.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: unspecified)
        terminal.insertText("NOMOO_INPUT_中文", replacementRange: unspecified)
        guard !terminal.hasMarkedText(), terminal.markedRange() == unspecified else { finish("commit marked text") }
        terminal.send("'")
        terminal.submit()
        wait("Chinese text through PTY", for: { self.hasOutput("NOMOO_INPUT_中文") }) {
            self.results.append("appkit_marked_text_query_cancel_and_commit=true")
            self.results.append("ime_anchor_inside_terminal=true")
            self.results.append("unicode_commit_reaches_shell=true")
            self.finish()
        }
    }

    private func hasOutput(_ expected: String) -> Bool {
        terminal?.snapshot()?.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespaces) == expected
        } == true
    }

    private func wait(_ stage: String, until deadline: DispatchTime = .now() + 8,
                      for ready: @escaping () -> Bool, then run: @escaping () -> Void) {
        if ready() { run() }
        else if DispatchTime.now() > deadline { finish(stage) }
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.wait(stage, until: deadline, for: ready, then: run)
            }
        }
    }

    private func finish(_ failure: String? = nil) -> Never {
        if let latency { latency.finish(reason: failure ?? "unexpected fixture termination", terminal: terminal) }
        var passed = failure == nil
        if let failure { results.append("failed=\(failure)") }
        results.append("result=\(passed ? "pass" : "fail")")
        do { try (results.joined(separator: "\n") + "\n").write(to: report, atomically: true, encoding: .utf8) }
        catch { passed = false }
        terminal?.close()
        TerminalPaste.shared.clear()
        pasteboard.releaseGlobally()
        exit(passed ? 0 : 1)
    }

    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 2, args[1] == "--latency-echo" { InputLatency.runHelper() }
        let measureLatency = args.count == 3 && args[2] == "--latency"
        guard args.count == 2 || measureLatency else {
            fputs("Usage: Nomoo REPORT [--latency]\n", stderr)
            exit(2)
        }
        let app = NSApplication.shared
        let delegate = InputSmoke(report: URL(fileURLWithPath: args[1]), measureLatency: measureLatency)
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class InputLatency {
    private struct Key {
        let code: UInt16
        let byte: UInt8
        var text: String { String(UnicodeScalar(byte)) }
    }

    private struct Trial: Encodable {
        let ordinal: Int
        let key: String
        let dispatchTicks: UInt64
        let observedTicks: UInt64
        let milliseconds: Double
        let polls: Int
        let windowKey: Bool
        let appActive: Bool
        let windowOcclusionVisible: Bool
    }

    private struct Result: Encodable {
        let status: String
        let failure: String?
        let method = "appkit_window_key_down_to_pty_reply_observed_in_ghostty_terminal_buffer"
        let diagnostic = true
        let requestedPollIntervalMilliseconds = 1
        let warmupsCompleted: Int
        let timebaseNumerator: UInt32
        let timebaseDenominator: UInt32
        let helperPID: pid_t?
        let p50Milliseconds: Double?
        let p95Milliseconds: Double?
        let maxMilliseconds: Double?
        let samples: [Trial]
    }

    private static let warmups = 10
    private static let trials = 100
    private static let keys = [Key(code: 0, byte: 97), Key(code: 1, byte: 115),
                               Key(code: 2, byte: 100), Key(code: 3, byte: 102)]
    private static let ready = "NOMOO_LOOPBACK_READY"
    private let report: URL
    private var timebase = mach_timebase_info_data_t()
    private var helperPID: pid_t?
    private var warmupsCompleted = 0
    private var samples: [Trial] = []

    init(report: URL) {
        self.report = report
        mach_timebase_info(&timebase)
    }

    static func helperCommand(_ executable: String) -> String {
        let quoted = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "/usr/bin/env \(quoted) --latency-echo"
    }

    func start(window: NSWindow, terminal: TerminalView, until deadline: DispatchTime = .now() + 8) {
        if hasLine(Self.ready, in: terminal), let pid = terminal.foregroundPID {
            helperPID = pid
            dispatch(ordinal: 1, window: window, terminal: terminal)
        } else if DispatchTime.now() >= deadline {
            finish(reason: "Raw PTY loopback helper did not become ready.", terminal: terminal)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self.start(window: window, terminal: terminal, until: deadline)
            }
        }
    }

    private func dispatch(ordinal: Int, window: NSWindow, terminal: TerminalView) {
        let key = Self.keys[(ordinal - 1) % Self.keys.count]
        let marker = Self.marker(ordinal, key)
        guard terminal.window === window, window.firstResponder === terminal,
              terminal.foregroundPID == helperPID, !hasLine(marker, in: terminal),
              let down = keyEvent(.keyDown, window: window, key: key),
              let up = keyEvent(.keyUp, window: window, key: key) else {
            finish(reason: "AppKit responder, PTY identity or marker was invalid for trial \(ordinal).",
                   terminal: terminal)
        }
        let start = mach_absolute_time()
        window.sendEvent(down)
        window.sendEvent(up)
        observe(ordinal: ordinal, key: key, marker: marker, dispatched: start, polls: 1,
                window: window, terminal: terminal, deadline: .now() + 2)
    }

    private func observe(ordinal: Int, key: Key, marker: String, dispatched: UInt64, polls: Int,
                         window: NSWindow, terminal: TerminalView, deadline: DispatchTime) {
        if hasLine(marker, in: terminal) {
            let observed = mach_absolute_time()
            if ordinal <= Self.warmups {
                warmupsCompleted += 1
            } else {
                let milliseconds = Double(observed - dispatched) * Double(timebase.numer)
                    / Double(timebase.denom) / 1_000_000
                samples.append(Trial(ordinal: ordinal, key: key.text, dispatchTicks: dispatched,
                                     observedTicks: observed, milliseconds: milliseconds, polls: polls,
                                     windowKey: window.isKeyWindow, appActive: NSApp.isActive,
                                     windowOcclusionVisible: window.occlusionState.contains(.visible)))
            }
            if ordinal == Self.warmups + Self.trials { finish(terminal: terminal) }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(8)) {
                self.dispatch(ordinal: ordinal + 1, window: window, terminal: terminal)
            }
        } else if DispatchTime.now() >= deadline {
            finish(reason: "No matching PTY reply for trial \(ordinal).", terminal: terminal)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1)) {
                self.observe(ordinal: ordinal, key: key, marker: marker, dispatched: dispatched, polls: polls + 1,
                             window: window, terminal: terminal, deadline: deadline)
            }
        }
    }

    private func keyEvent(_ type: NSEvent.EventType, window: NSWindow, key: Key) -> NSEvent? {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, characters: key.text, charactersIgnoringModifiers: key.text,
                         isARepeat: false, keyCode: key.code)
    }

    private func hasLine(_ expected: String, in terminal: TerminalView) -> Bool {
        terminal.snapshot()?.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == expected
        } == true
    }

    private static func marker(_ ordinal: Int, _ key: Key) -> String { "NOMOO_LOOPBACK \(ordinal) \(key.text)" }

    func finish(reason: String? = nil, terminal: TerminalView?) -> Never {
        let sorted = samples.map(\.milliseconds).sorted()
        let complete = reason == nil && sorted.count == Self.trials
        let result = Result(status: complete ? "complete" : "rejected", failure: reason,
                            warmupsCompleted: warmupsCompleted, timebaseNumerator: timebase.numer,
                            timebaseDenominator: timebase.denom, helperPID: helperPID,
                            p50Milliseconds: complete ? sorted[49] : nil,
                            p95Milliseconds: complete ? sorted[94] : nil,
                            maxMilliseconds: complete ? sorted.last : nil, samples: samples)
        terminal?.close()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(result).write(to: report, options: .atomic)
        } catch {
            fputs("Nomoo input loopback: report writing failed: \(error)\n", stderr)
            exit(2)
        }
        exit(complete ? 0 : 1)
    }

    // This branch runs in the fixture's child process, before NSApplication
    // starts. Raw mode disables kernel echo, so only our reply proves PTY input.
    static func runHelper() -> Never {
        var config = termios()
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1,
              tcgetattr(STDIN_FILENO, &config) == 0 else { exit(2) }
        cfmakeraw(&config)
        guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &config) == 0 else { exit(2) }
        do {
            try writeHelperLine(ready)
            for ordinal in 1...(warmups + trials) {
                let expected = keys[(ordinal - 1) % keys.count]
                var byte: UInt8 = 0
                guard read(STDIN_FILENO, &byte, 1) == 1, byte == expected.byte else {
                    try writeHelperLine("NOMOO_LOOPBACK_UNEXPECTED \(ordinal) \(byte)")
                    exit(1)
                }
                try writeHelperLine(marker(ordinal, expected))
            }
            // Keep the PTY open until the host has observed the last marker.
            var extra: UInt8 = 0
            _ = read(STDIN_FILENO, &extra, 1)
        } catch {
            exit(2)
        }
        exit(0)
    }

    private static func writeHelperLine(_ line: String) throws {
        try FileHandle.standardOutput.write(contentsOf: Data("\r\n\(line)\r\n".utf8))
    }
}

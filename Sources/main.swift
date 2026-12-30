import AppKit
import GhosttyKit

// A developer may launch the app from a terminal in the installed release.
// Clear that terminal's routing and IDs before Ghostty snapshots the environment.
TerminalContext.clearInheritedEnvironment()

final class Host: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let engine: TerminalEngine
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 580),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    fileprivate var tabs: [TerminalView] = []
    private var selected: Int?
    private var occlusionChanges = 0
    private let smokeReport: URL?
    private let diagnosticReport: URL?

    init(engine: TerminalEngine, smokeReport: URL?, diagnosticReport: URL?) {
        self.engine = engine
        self.smokeReport = smokeReport
        self.diagnosticReport = diagnosticReport
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.center()
        window.delegate = self
        window.isRestorable = false
        if diagnosticReport != nil { window.level = .floating }
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(srgbRed: 0.09, green: 0.094, blue: 0.10, alpha: 1)
        NSApp.mainMenu = makeMenu()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        newTerminal()
        if let smokeReport { runSmokeTest(report: smokeReport) }
        if let diagnosticReport { runDiagnostic(report: diagnosticReport) }
    }

    private func makeMenu() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            bar.addItem(item)
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            return submenu
        }
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String, target: AnyObject?) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = target
        }
        add(menu("Nomoo"), "Quit Nomoo", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        let session = menu("Terminal")
        add(session, "New Terminal", #selector(newTerminal), "t", target: self)
        add(session, "Close Terminal", #selector(closeTerminal), "w", target: self)
        add(session, "Next Terminal", #selector(nextTerminal), "]", target: self)
        add(session, "Previous Terminal", #selector(previousTerminal), "[", target: self)
        add(session, "Hide or Restore Terminal", #selector(toggleTerminal), "h", target: self)
        let edit = menu("Edit")
        add(edit, "Copy", #selector(TerminalView.copy(_:)), "c", target: nil)
        add(edit, "Paste", #selector(TerminalView.paste(_:)), "v", target: nil)
        let view = menu("View")
        add(view, "Increase Font Size", #selector(zoomIn), "+", target: self)
        add(view, "Decrease Font Size", #selector(zoomOut), "-", target: self)
        add(view, "Reset Font Size", #selector(zoomReset), "0", target: self)
        return bar
    }

    @objc fileprivate func newTerminal() {
        guard let content = window.contentView else { return }
        let terminal = TerminalView(frame: content.bounds)
        terminal.autoresizingMask = [.width, .height]
        terminal.isHidden = true
        content.addSubview(terminal)
        guard terminal.start(engine: engine, command: "/bin/zsh -f -i") else {
            terminal.removeFromSuperview()
            NSApp.presentError(NSError(domain: "Nomoo", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Ghostty could not create a terminal surface."]))
            return
        }
        tabs.append(terminal)
        select(tabs.count - 1)
    }

    @objc fileprivate func closeTerminal() {
        guard let selected else { return }
        removeTerminal(at: selected)
    }

    private func removeTerminal(at index: Int) {
        window.makeFirstResponder(nil)
        let terminal = tabs.remove(at: index)
        terminal.close()
        terminal.removeFromSuperview()
        select(tabs.isEmpty ? nil : min(index, tabs.count - 1))
    }

    @objc private func toggleTerminal() {
        select(selected == nil && !tabs.isEmpty ? lastSelected : nil)
    }

    private var lastSelected = 0
    @objc private func nextTerminal() { step(by: 1) }
    @objc private func previousTerminal() { step(by: -1) }
    private func step(by offset: Int) {
        guard !tabs.isEmpty else { return }
        select(selected.map { ($0 + tabs.count + offset) % tabs.count } ?? lastSelected)
    }

    fileprivate func select(_ index: Int?) {
        selected = index
        if let index { lastSelected = index }
        presentSelection()
    }

    private var active: TerminalView? { selected.map { tabs[$0] } }

    private func presentSelection() {
        for (index, tab) in tabs.enumerated() {
            tab.setPresented(index == selected, focused: index == selected && window.isKeyWindow)
        }
        window.makeFirstResponder(active)
        if let selected {
            window.title = "Nomoo — Terminal \(selected + 1) / \(tabs.count)"
        } else {
            window.title = tabs.isEmpty ? "Nomoo — ⌘T to open a terminal" : "Nomoo — Terminal hidden"
        }
    }

    @objc private func zoomIn() { active?.action("increase_font_size:1") }
    @objc private func zoomOut() { active?.action("decrease_font_size:1") }
    @objc private func zoomReset() { active?.action("reset_font_size") }

    func applicationDidBecomeActive(_ notification: Notification) {
        if let app = engine.app { ghostty_app_set_focus(app, true) }
        presentSelection()
    }
    func applicationDidResignActive(_ notification: Notification) {
        if let app = engine.app { ghostty_app_set_focus(app, false) }
        active?.setPresented(true, focused: false)
    }
    func windowDidBecomeKey(_ notification: Notification) { presentSelection() }
    func windowDidResignKey(_ notification: Notification) { active?.setPresented(true, focused: false) }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        occlusionChanges += 1
        presentSelection()
    }
    func windowDidChangeScreen(_ notification: Notification) { tabs.forEach { $0.updateGeometry() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        window.makeFirstResponder(nil)
        for tab in tabs {
            tab.close()
            tab.removeFromSuperview()
        }
        tabs.removeAll()
        selected = nil
    }
}

// AppKit reads this in milliseconds. Registration leaves explicit user preferences intact.
UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 220])
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let arguments = ProcessInfo.processInfo.arguments
let smokeReport = arguments.count == 3 && arguments[1] == "--smoke-report"
    ? URL(fileURLWithPath: arguments[2]) : nil
let diagnosticReport = arguments.count == 3 && arguments[1] == "--diagnostic-report"
    ? URL(fileURLWithPath: arguments[2]) : nil
let isBenchmarkSample = arguments.dropFirst().first == "--benchmark-sample"
let testMode = (arguments.count == 4 || arguments.count == 5) && arguments[1] == "--test-state-and-socket"
AppLanguage.current = testMode ? .english : AppLanguage.load()
let startupReport = testMode && arguments.count == 5 ? URL(fileURLWithPath: arguments[4]) : nil
let stateFile = testMode ? URL(fileURLWithPath: arguments[2])
    : NomooProfile.current.workspaceFile
let configDirectory = testMode ? stateFile.deletingLastPathComponent() : TerminalConfig.directory
let interactive = !isBenchmarkSample && smokeReport == nil && diagnosticReport == nil && startupReport == nil
var settingsFile: SettingsFile?
var terminalFile: TerminalConfig?
var configFailure: String?
if interactive {
    let legacy = testMode ? GeneralPreferences() : GeneralPreferences.load()
    do {
        terminalFile = try TerminalConfig(directory: configDirectory,
            migrating: legacy,
            oldTheme: testMode ? nil : stateFile.deletingLastPathComponent().appendingPathComponent(TerminalAppearance.filename))
    } catch { configFailure = "ghostty.conf — " + error.localizedDescription }
    // A damaged terminal configuration must not hide existing privacy settings.
    do {
        let hasLegacyConfig = FileManager.default.fileExists(atPath: configDirectory.appendingPathComponent("config").path)
        let migrated = hasLegacyConfig ? terminalFile?.withoutTheme.applying(to: legacy) ?? legacy : legacy
        settingsFile = try SettingsFile(directory: configDirectory, legacy: stateFile.deletingLastPathComponent(),
            preferences: migrated, isolated: testMode)
        if let value = settingsFile?.value { AppLanguage.current = AppLanguage(rawValue: value.language) ?? .system }
    } catch {
        configFailure = [configFailure, "settings.jsonc — " + error.localizedDescription]
            .compactMap { $0 }.joined(separator: "\n")
    }
}
@MainActor
func startupFailure(_ reason: String) -> Never {
    let report = reason + "\n" + ApplicationInfo().diagnostics
    fputs(report + "\n", stderr)
    if interactive && !testMode {
        let alert = NomooAlert()
        alert.messageText = localized("Nomoo could not start")
        alert.informativeText = reason + "\n" + localized("Reinstall the complete application and try again.")
        alert.addButton(withTitle: localized("Quit Nomoo"))
        alert.addButton(withTitle: localized("Copy Diagnostics"))
        app.activate()
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
        }
    }
    exit(1)
}
guard let resource = Bundle.main.resourceURL, Bundle.main.url(forResource: "m0", withExtension: "ghostty") != nil else {
    MainActor.assumeIsolated { startupFailure(localized("Terminal resources are missing.")) }
}
let configPath = resource.appendingPathComponent("m0.ghostty").path
let fontConfig = settingsFile.map { "\n" + $0.value.preferences(nil).fontConfig } ?? ""
guard let engine = TerminalEngine(configPath: configPath, overrides: (terminalFile?.text ?? "") + fontConfig) else {
    MainActor.assumeIsolated { startupFailure(localized("Ghostty initialization failed.")) }
}
let host: NSApplicationDelegate
if isBenchmarkSample {
    guard arguments.count == 3 else {
        fputs("Usage: Nomoo --benchmark-sample request.json\n", stderr)
        exit(2)
    }
    do {
        let request = try TerminalBenchmarkRequest.read(from: arguments[2])
        host = TerminalBenchmarkHost(engine: engine, request: request)
    } catch {
        fputs("Nomoo benchmark: invalid request: \(error)\n", stderr)
        exit(2)
    }
} else if smokeReport != nil || diagnosticReport != nil {
    host = Host(engine: engine, smokeReport: smokeReport, diagnosticReport: diagnosticReport)
} else {
    host = MainActor.assumeIsolated {
        NomooApplication(engine: engine, stateFile: stateFile, socketOverride: testMode ? arguments[3] : nil,
                         testMode: testMode, startupReport: startupReport, terminalFile: terminalFile, settingsFile: settingsFile, configFailure: configFailure)
    }
}
app.delegate = host
app.run()

extension Host {
    fileprivate func runDiagnostic(report: URL) {
        let counts = [1, 5, 10, 20, 1]
        var rows = ["stage,terminals,visible,host_phys_bytes,host_cpu_pct,sample_seconds"]
        func sample(_ stage: Int) {
            guard stage < counts.count else {
                do {
                    try (rows.joined(separator: "\n") + "\n").write(to: report, atomically: true, encoding: .utf8)
                    NSApp.terminate(nil)
                } catch {
                    fputs("Nomoo diagnostic: \(error)\n", stderr)
                    exit(1)
                }
                return
            }
            let count = counts[stage]
            while tabs.count < count {
                let previous = tabs.count
                newTerminal()
                guard tabs.count > previous else { exit(1) }
            }
            while tabs.count > count { closeTerminal() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let start = HostSample()
                let visibleAtStart = self.window.occlusionState.contains(.visible) && self.active != nil
                let occlusionChanges = self.occlusionChanges
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    let end = HostSample()
                    guard let bytes = end.bytes else { exit(1) }
                    let visible = visibleAtStart && self.occlusionChanges == occlusionChanges &&
                        self.window.occlusionState.contains(.visible) && self.active != nil ? 1 : 0
                    rows.append("\(stage + 1),\(count),\(visible),\(bytes),\(end.cpuPercent(since: start)),\(end.time - start.time)")
                    sample(stage + 1)
                }
            }
        }
        sample(0)
    }

    fileprivate func runSmokeTest(report: URL) {
        guard let first = tabs.first else { exit(1) }
        let settleSeconds = 2.0
        let samplesPerStage = 3
        let includeMemoryDetails = ProcessInfo.processInfo.environment["NOMOO_SMOKE_SETTLED_FOOTPRINT"] == "1"
        let extraSampleTimes = [30.0, 60.0]
        var observations = [
            "host_pid=\(getpid())",
            "cycle_settle_seconds=\(settleSeconds) samples_per_stage=\(samplesPerStage) sample_interval_seconds=1",
        ]
        var retainedProcesses = Set<SmokeProcess>()
        var retainedShell: SmokeProcess?
        var verifiedShellExits = 0
        func now() -> Double { ProcessInfo.processInfo.systemUptime }

        func finish(_ ok: Bool) {
            observations.append("result=\(ok ? "pass" : "fail")")
            do {
                try (observations.joined(separator: "\n") + "\n").write(to: report, atomically: true, encoding: .utf8)
            } catch {
                fputs("Nomoo smoke: \(error)\n", stderr)
                exit(2)
            }
            applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            exit(ok ? 0 : 1)
        }
        func fail(_ reason: String) {
            observations.append("failure=\(reason)")
            finish(false)
        }
        func descendants(shells: Set<pid_t>) -> Set<SmokeProcess>? {
            BenchmarkProcessSample.descendants(of: getpid(), shells: shells).map { processes in
                Set(processes.map { SmokeProcess(pid: $0.pid, start: $0.start, name: $0.name) })
            }
        }
        func shell(_ terminal: TerminalView) -> SmokeProcess? {
            guard let pid = terminal.foregroundPID,
                  BenchmarkProcessSample.processName(of: pid) == "zsh",
                  let start = BenchmarkProcessSample.processStart(of: pid) else { return nil }
            return SmokeProcess(pid: pid, start: start, name: "zsh")
        }
        func waitForShells(_ count: Int, deadline: Double,
                           then ready: @escaping ([SmokeProcess], Set<SmokeProcess>) -> Void) {
            let shells = tabs.compactMap(shell)
            let pids = Set(shells.map(\.pid))
            if tabs.count == count, shells.count == count, pids.count == count,
               let processes = descendants(shells: pids), Set(shells).isSubset(of: processes),
               processes.filter({ $0.name == "zsh" }).count == count {
                ready(shells, processes)
            } else if now() < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    waitForShells(count, deadline: deadline, then: ready)
                }
            } else {
                fail("expected \(count) distinct foreground zsh processes, observed \(pids.count)")
            }
        }
        func waitForHistory(deadline: Double) {
            let snapshot = first.snapshot() ?? ""
            guard snapshot.contains("\nNOMOO_HISTORY_END 10000") else {
                if now() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitForHistory(deadline: deadline) }
                } else {
                    observations.append("hidden history marker timed out; snapshot tail=\(snapshot.suffix(300).debugDescription)")
                    finish(false)
                }
                return
            }
            let lines = Set(snapshot.split(separator: "\n").filter { $0.hasPrefix("nomoo ") })
            observations.append("hidden_history_unique_lines=\(lines.count)")
            select(0)
            let restored = first.snapshot() == snapshot && window.firstResponder === first
            observations.append("restored_history_and_focus=\(restored)")
            guard lines.count == 10000 && restored else { finish(false); return }
            waitForShells(2, deadline: now() + 5) { shells, processes in
                returnToOne(cycle: 0, shells: shells, processes: processes)
            }
        }
        func runCycle(_ cycle: Int) {
            guard cycle <= 10 else {
                observations.append("open_close_cycles_1_20_1=10")
                observations.append("verified_shell_exits=\(verifiedShellExits)")
                finish(verifiedShellExits == 190)
                return
            }
            for _ in 1..<20 { self.newTerminal() }
            guard tabs.count == 20 else { fail("cycle \(cycle): could not open 20 terminals"); return }
            waitForShells(20, deadline: now() + 5) { shells, processes in
                returnToOne(cycle: cycle, shells: shells, processes: processes)
            }
        }
        func returnToOne(cycle: Int, shells: [SmokeProcess], processes: Set<SmokeProcess>) {
            guard let retainedShell, shells.first == retainedShell,
                  retainedProcesses.isSubset(of: processes) else {
                fail("cycle \(cycle): the original zsh or a retained process changed")
                return
            }
            let closingShells = Array(shells.dropFirst())
            let closingProcesses = processes.subtracting(retainedProcesses)
            guard Set(closingShells).isSubset(of: closingProcesses),
                  tabs.allSatisfy({ $0.surface != nil }) else {
                fail("cycle \(cycle): missing process or surface before close")
                return
            }
            let closingTerminals = Array(tabs.dropFirst())
            let views = closingTerminals.map(WeakTerminal.init)
            while tabs.count > 1 { removeTerminal(at: tabs.count - 1) }
            let closedAt = now()
            guard closingTerminals.allSatisfy({ $0.surface == nil }) else {
                fail("cycle \(cycle): a closed view still has a surface")
                return
            }
            let closedPIDs = closingProcesses.map(\.pid).sorted().map(String.init).joined(separator: ",")
            observations.append("cycle_teardown cycle=\(cycle) surfaces_cleared=\(views.count) closing_pids=\(closedPIDs)")

            func measure(at target: Double, tolerance: Double = 0.75,
                         record: @escaping (UInt64, Double, Bool) -> Void) {
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, closedAt + target - now())) { [self] in
                    let host = HostSample()
                    let delay = host.time - closedAt
                    let attached = window.contentView?.subviews.compactMap { $0 as? TerminalView } ?? []
                    let processes = descendants(shells: [retainedShell.pid])
                    let remaining = closingProcesses.filter { !$0.exited }
                    let liveViews = views.filter { $0.value != nil }.count
                    guard abs(delay - target) <= tolerance, let bytes = host.bytes, bytes > 0,
                          tabs.count == 1, active === first, attached.count == 1, attached.first === first,
                          first.surface != nil, shell(first) == retainedShell,
                          processes == retainedProcesses, remaining.isEmpty, liveViews == 0 else {
                        fail("cycle \(cycle): invalid sample, delay=\(delay) live_views=\(liveViews) remaining_pids=\(remaining.map(\.pid).sorted()) descendants=\(processes?.map(\.pid).sorted() ?? [])")
                        return
                    }
                    record(bytes, delay, window.occlusionState.contains(.visible))
                }
            }
            func memory(stage: String, delay: Double, visible: Bool) -> Bool {
                guard let details = HostMemoryDetails() else {
                    fail("cycle \(cycle): task memory details unavailable at \(stage)")
                    return false
                }
                observations.append("cycle_memory stage=\(stage) cycle=\(cycle) seconds_after_close=\(delay) window_visible=\(visible) \(details.reportFields)")
                return true
            }
            func measureSettled(_ index: Int) {
                guard index < extraSampleTimes.count else { runCycle(cycle + 1); return }
                let target = extraSampleTimes[index]
                measure(at: target, tolerance: 2.5) { _, delay, visible in
                    guard memory(stage: "settled\(Int(target))", delay: delay, visible: visible) else { return }
                    measureSettled(index + 1)
                }
            }
            func sample(_ index: Int) {
                measure(at: settleSeconds + Double(index)) { bytes, delay, visible in
                    observations.append("cycle_sample cycle=\(cycle) sample=\(index + 1) seconds_after_close=\(delay) host_phys_bytes=\(bytes) window_visible=\(visible)")
                    if index + 1 < samplesPerStage {
                        sample(index + 1)
                        return
                    }
                    observations.append("cycle_cleanup cycle=\(cycle) shell_exits=\(closingShells.count) process_exits=\(closingProcesses.count) views_released=\(views.count)")
                    if cycle > 0 { verifiedShellExits += closingShells.count }
                    if includeMemoryDetails && (cycle == 0 || cycle == 10) {
                        let stage = cycle == 0 ? "baseline" : "cycle10"
                        guard memory(stage: stage, delay: delay, visible: visible) else { return }
                        if cycle == 10 {
                            measureSettled(0)
                            return
                        }
                    }
                    runCycle(cycle + 1)
                }
            }
            sample(0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            waitForShells(1, deadline: now() + 5) { shells, processes in
                retainedShell = shells[0]
                retainedProcesses = processes
                let retainedPIDs = processes.map(\.pid).sorted().map(String.init).joined(separator: ",")
                observations.append("retained_shell_pid=\(shells[0].pid) retained_descendant_pids=\(retainedPIDs)")
                // Send a shell command while visible, then hide the surface before it writes.
                first.send("sleep 1; /usr/bin/awk 'BEGIN {for(i=1;i<=10000;i++) printf \"nomoo %05d | abcdefghijklmnopqrstuvwxyz 0123456789\\n\",i; print \"NOMOO_HISTORY_END 10000\"}'")
                first.submit()
                self.newTerminal()
                observations.append("hidden_during_history=\(first.isHidden)")
                waitForHistory(deadline: now() + 15)
            }
        }
    }
}

private struct SmokeProcess: Hashable {
    let pid: pid_t
    let start: UInt64?
    let name: String?

    var exited: Bool {
        if kill(pid, 0) == -1 && errno == ESRCH { return true }
        guard let start, let current = BenchmarkProcessSample.processStart(of: pid) else { return false }
        return current != start
    }
}

private final class WeakTerminal {
    weak var value: TerminalView?
    init(_ value: TerminalView) { self.value = value }
}

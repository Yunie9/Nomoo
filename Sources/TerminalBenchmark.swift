import AppKit
import CoreGraphics
import Darwin
import GhosttyKit

struct TerminalBenchmarkRequest: Decodable {
    enum Workload: String, Codable { case idle, history }

    let report: URL
    let terminals: Int
    let workload: Workload
    let round: Int
    let warmupSeconds: Double
    let sampleSeconds: Double
    let diagnostic: Bool

    static func read(from path: String) throws -> Self {
        let request = try JSONDecoder().decode(Self.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard [1, 5, 10, 20].contains(request.terminals), request.round > 0,
              request.report.isFileURL, request.report.path.hasPrefix("/"),
              request.warmupSeconds.isFinite, request.sampleSeconds.isFinite,
              request.diagnostic
                ? (0...3600).contains(request.warmupSeconds) && (1...3600).contains(request.sampleSeconds)
                : request.warmupSeconds == 60 && request.sampleSeconds == 60 else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        return request
    }
}

private struct BenchmarkSize: Codable, Equatable {
    let columns: UInt16
    let rows: UInt16
    let pixelWidth: UInt32
    let pixelHeight: UInt32

    init(_ size: ghostty_surface_size_s) {
        columns = size.columns
        rows = size.rows
        pixelWidth = size.width_px
        pixelHeight = size.height_px
    }

    init(_ size: winsize) {
        columns = size.ws_col
        rows = size.ws_row
        pixelWidth = UInt32(size.ws_xpixel)
        pixelHeight = UInt32(size.ws_ypixel)
    }
}

private struct BenchmarkSample: Encodable {
    let time: Double
    let visible: Int
    let hostBytes: UInt64
    let hostCPUSeconds: Double
    let processes: [BenchmarkProcessSample]
}

private struct TerminalBenchmarkReport: Encodable {
    var valid = false
    var failure: String?
    var grid: BenchmarkSize?
    var ttyGrid: BenchmarkSize?
    var windowWidth: Double?
    var windowHeight: Double?
    var contentWidth: Double?
    var contentHeight: Double?
    var backingScale: Double?
    var displayID: UInt32?
    var displayWidth: Int?
    var displayHeight: Int?
    var historyLinesPerTerminal: Int?
    var observedWarmupSeconds: Double?
    var shellPIDs: [pid_t] = []
    var samples: [BenchmarkSample] = []
    var windowGeometrySource = "appkit-window-content"
    let application = "Nomoo"
    let hostPID = getpid()
    let hostStart = BenchmarkProcessSample.processStart(of: getpid())
    let helperPIDs: [pid_t] = []
    let terminals: Int
    let workload: TerminalBenchmarkRequest.Workload
    let round: Int
    let warmupSeconds: Double
    let sampleSeconds: Double
    let diagnostic: Bool

    init(request: TerminalBenchmarkRequest) {
        terminals = request.terminals
        workload = request.workload
        round = request.round
        warmupSeconds = request.warmupSeconds
        sampleSeconds = request.sampleSeconds
        diagnostic = request.diagnostic
    }
}

/// Dedicated tab-layout test window. No product state or automation socket is opened.
final class TerminalBenchmarkHost: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private struct WindowIssue: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static let shellPrompt = "NOMOO_BENCH_READY>"

    private let engine: TerminalEngine
    private let request: TerminalBenchmarkRequest
    private var report: TerminalBenchmarkReport
    private var window: NSWindow?
    private var terminals: [TerminalView] = []
    private var pendingHistory = Set<Int>()
    private var setupDeadline: Double = 0
    private var samplingDeadline: Double = 0
    private var warmupStarted: Double = 0
    private var monitoringVisibility = false
    private var expectedWindowBounds: CGRect?
    private var finishing = false

    init(engine: TerminalEngine, request: TerminalBenchmarkRequest) {
        self.engine = engine
        self.request = request
        report = TerminalBenchmarkReport(request: request)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !request.diagnostic, let issue = Self.displayIssue() {
            finish(failure: issue)
        }
        let frame = NSRect(x: 0, y: 0, width: 920, height: 580)
        let benchmarkWindow = NSWindow(contentRect: frame, styleMask: [.titled, .closable],
                                       backing: .buffered, defer: false)
        window = benchmarkWindow
        benchmarkWindow.title = "Nomoo Benchmark · \(request.terminals) · \(request.workload.rawValue)"
        benchmarkWindow.delegate = self
        benchmarkWindow.isRestorable = false
        benchmarkWindow.isReleasedWhenClosed = false
        if !request.diagnostic, let screen = NSScreen.screens.first(where: { Self.displayID(for: $0) == CGMainDisplayID() }) {
            let area = screen.visibleFrame
            let size = benchmarkWindow.frame.size
            benchmarkWindow.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
        } else {
            benchmarkWindow.center()
        }
        benchmarkWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard let content = benchmarkWindow.contentView else { finish(failure: "Benchmark window has no content view.") }

        for index in 0..<request.terminals {
            let terminal = TerminalView(frame: content.bounds)
            terminal.autoresizingMask = [.width, .height]
            terminal.isHidden = index != 0
            content.addSubview(terminal)
            let command = "/usr/bin/env -u HISTFILE 'PS1=\(Self.shellPrompt) ' /bin/zsh -f -i"
            guard terminal.start(engine: engine, command: command) else {
                finish(failure: "Could not create terminal \(index + 1).")
            }
            terminals.append(terminal)
        }
        refreshPresentation()
        benchmarkWindow.makeFirstResponder(terminals[0])
        setupDeadline = ProcessInfo.processInfo.systemUptime + 15
        waitForShells()
    }

    private func refreshPresentation() {
        for (index, terminal) in terminals.enumerated() {
            terminal.setPresented(index == 0, focused: index == 0 && window?.isKeyWindow == true && NSApp.isActive)
        }
    }

    private func waitForShells() {
        let pids = terminals.compactMap(\.foregroundPID).filter { BenchmarkProcessSample.processName(of: $0) == "zsh" }
        let ready = terminals.allSatisfy { $0.snapshot()?.contains(Self.shellPrompt) == true }
        if ready && pids.count == request.terminals && Set(pids).count == request.terminals {
            if !request.diagnostic && !isFrontmost {
                retrySetup("Benchmark window did not become visible and frontmost \(visibilityDetail).", then: waitForShells)
                return
            }
            report.shellPIDs = pids
            if request.workload == .idle {
                beginWarmup()
                return
            }
            pendingHistory = Set(terminals.indices)
            guard let history = Bundle.main.url(forResource: "history", withExtension: "sh") else {
                finish(failure: "The application is missing the benchmark history resource.")
            }
            let quotedPath = "'" + history.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            for terminal in terminals {
                terminal.send("/bin/sh " + quotedPath)
                terminal.submit()
            }
            setupDeadline = ProcessInfo.processInfo.systemUptime + 30
            waitForHistory()
            return
        }
        retrySetup("Could not confirm an interactive shell prompt for every terminal.", then: waitForShells)
    }

    private func waitForHistory() {
        for index in pendingHistory.sorted() where terminals[index].foregroundPID == report.shellPIDs[index] {
            let finished = autoreleasepool { () -> Bool in
                guard let snapshot = terminals[index].snapshot(),
                      snapshot.contains("\nNOMOO_HISTORY_END 10000") else { return false }
                var count = 0
                for line in snapshot.split(separator: "\n") {
                    guard line.hasPrefix("nomoo ") else { continue }
                    let expected = String(format: "nomoo %05d | abcdefghijklmnopqrstuvwxyz 0123456789", count + 1)
                    guard line == expected else {
                        finish(failure: "Terminal \(index + 1) has missing, wrapped or out-of-order history lines.")
                    }
                    count += 1
                }
                guard count == 10_000 else {
                    finish(failure: "Terminal \(index + 1) retained \(count) of the 10,000 history lines.")
                }
                return true
            }
            if finished { pendingHistory.remove(index) }
        }
        if pendingHistory.isEmpty {
            report.historyLinesPerTerminal = 10_000
            beginWarmup()
        } else {
            let stalled = pendingHistory.sorted().map { String($0 + 1) }.joined(separator: ", ")
            retrySetup("History generation did not finish for terminals \(stalled).", then: waitForHistory)
        }
    }

    private func retrySetup(_ failure: String, then retry: @escaping () -> Void) {
        guard ProcessInfo.processInfo.systemUptime < setupDeadline else { finish(failure: failure) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: retry)
    }

    private func beginWarmup() {
        guard let window, let screen = window.screen,
              let display = Self.displayID(for: screen),
              let grid = currentGrid() else {
            finish(failure: "Benchmark terminal grids are missing or differ.")
        }
        guard let ttyGrid = currentTTYGrid(), ttyGrid.columns == grid.columns, ttyGrid.rows == grid.rows else {
            retrySetup("Benchmark PTYs did not converge on the surface grid.", then: beginWarmup)
            return
        }
        report.grid = grid
        report.ttyGrid = ttyGrid
        report.contentWidth = window.contentView.map { Double($0.bounds.width) }
        report.contentHeight = window.contentView.map { Double($0.bounds.height) }
        report.backingScale = Double(window.backingScaleFactor)
        report.displayID = display
        report.displayWidth = CGDisplayPixelsWide(display)
        report.displayHeight = CGDisplayPixelsHigh(display)
        if request.diagnostic {
            report.windowWidth = report.contentWidth
            report.windowHeight = report.contentHeight
        } else {
            guard display == CGMainDisplayID() else {
                retrySetup("The benchmark window is on display \(display), outside the main display.", then: beginWarmup)
                return
            }
            do {
                let bounds = try formalWindowBounds()
                expectedWindowBounds = bounds
                report.windowGeometrySource = "cg-window-bounds"
                report.windowWidth = Double(bounds.width)
                report.windowHeight = Double(bounds.height)
            } catch {
                retrySetup(error.localizedDescription, then: beginWarmup)
                return
            }
        }

        monitoringVisibility = true
        checkConditions()
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(screenUnavailable), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenUnavailable), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenUnavailable), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        warmupStarted = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + request.warmupSeconds) { [self] in
            captureSample()
        }
    }

    private func currentGrid() -> BenchmarkSize? {
        let sizes = terminals.compactMap { $0.surface.map { BenchmarkSize(ghostty_surface_size($0)) } }
        guard sizes.count == request.terminals, let grid = sizes.first,
              grid.rows > 0, grid.columns >= 60, sizes.allSatisfy({ $0 == grid }) else { return nil }
        return grid
    }

    private func currentTTYGrid() -> BenchmarkSize? {
        let sizes = terminals.compactMap { terminal -> BenchmarkSize? in
            guard let surface = terminal.surface else { return nil }
            let name = ghostty_surface_tty_name(surface)
            defer { ghostty_string_free(name) }
            guard let pointer = name.ptr, name.len > 0, name.len < 32 else { return nil }
            let bytes = UnsafeRawBufferPointer(start: pointer, count: Int(name.len))
            let path = String(decoding: bytes, as: UTF8.self)
            let prefix = "/dev/ttys"
            let suffix = path.dropFirst(prefix.count)
            guard path.hasPrefix(prefix), (1...8).contains(suffix.count),
                  suffix.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
            let fd = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var size = winsize()
            let result = withUnsafeMutablePointer(to: &size) { ioctl(fd, TIOCGWINSZ, UnsafeMutableRawPointer($0)) }
            guard result == 0, size.ws_row > 0, size.ws_col > 0, size.ws_xpixel > 0, size.ws_ypixel > 0 else { return nil }
            return BenchmarkSize(size)
        }
        guard sizes.count == request.terminals, let first = sizes.first,
              sizes.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private var visibleCount: Int {
        guard window?.occlusionState.contains(.visible) == true, Self.displayIssue() == nil else { return 0 }
        return terminals.filter { !$0.isHidden && $0.window === window }.count
    }

    private var isFrontmost: Bool {
        visibleCount == 1 && window?.isKeyWindow == true && NSApp.isActive
    }

    private var visibilityDetail: String {
        "(visible=\(visibleCount), key=\(window?.isKeyWindow == true), active=\(NSApp.isActive))"
    }

    private func formalWindowBounds() throws -> CGRect {
        guard isFrontmost, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {
            throw WindowIssue(message: "The benchmark window is not frontmost \(visibilityDetail).")
        }
        guard let window, window.windowNumber > 0,
              let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else {
            throw WindowIssue(message: "The Window Server did not report the benchmark window.")
        }
        let owned = records.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == getpid()
                && $0[kCGWindowLayer as String] as? Int == 0
                && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
        }
        let windowID = CGWindowID(window.windowNumber)
        guard owned.count == 1, owned[0][kCGWindowNumber as String] as? CGWindowID == windowID,
              owned[0][kCGWindowAlpha as String] as? Double == 1,
              let index = records.firstIndex(where: { $0[kCGWindowNumber as String] as? CGWindowID == windowID }),
              let bounds = Self.windowBounds(owned[0]), !bounds.isEmpty else {
            throw WindowIssue(message: "Expected one opaque benchmark window. The Window Server reported \(owned.count) owned windows.")
        }
        guard CGDisplayBounds(CGMainDisplayID()).contains(bounds) else {
            throw WindowIssue(message: "The benchmark window extends outside the main display.")
        }
        for above in records[..<index] {
            guard let alpha = above[kCGWindowAlpha as String] as? Double else {
                throw WindowIssue(message: "The Window Server did not report the opacity of a higher window.")
            }
            if alpha > 0, Self.windowBounds(above).map({ bounds.intersects($0) }) != false {
                let layer = above[kCGWindowLayer as String] as? Int
                throw WindowIssue(message: "A higher window overlaps the benchmark (layer \(layer.map(String.init) ?? "unknown")).")
            }
        }
        return bounds
    }

    private static func windowBounds(_ record: [String: Any]) -> CGRect? {
        guard let dict = record[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: dict as CFDictionary)
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func displayIssue() -> String? {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return "The main display is asleep." }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { return "The desktop is locked." }
        if session?[kCGSessionOnConsoleKey] as? Bool != true
            || session?[kCGSessionLoginDoneKey] as? Bool != true { return "No active console session." }
        return nil
    }

    private func checkConditions() {
        guard monitoringVisibility, !request.diagnostic else { return }
        if let issue = Self.displayIssue() { finish(failure: issue) }
        guard isFrontmost else {
            finish(failure: "The benchmark window lost its single visible, frontmost terminal \(visibilityDetail).")
        }
        let display = CGMainDisplayID()
        guard report.displayID == display, report.displayWidth == CGDisplayPixelsWide(display),
              report.displayHeight == CGDisplayPixelsHigh(display),
              report.backingScale == window.map({ Double($0.backingScaleFactor) }),
              let expectedWindowBounds else {
            finish(failure: "The benchmark window changed display configuration.")
        }
        do {
            guard try formalWindowBounds() == expectedWindowBounds else {
                finish(failure: "The benchmark window moved or changed size.")
            }
        } catch {
            finish(failure: error.localizedDescription)
        }
    }

    @objc private func screenUnavailable(_ notification: Notification) {
        if monitoringVisibility && !request.diagnostic { finish(failure: "The system, display or console session was suspended.") }
    }

    private func captureSample() {
        checkConditions()
        guard currentGrid() == report.grid, currentTTYGrid() == report.ttyGrid else {
            finish(failure: "Terminal surface or PTY grid changed during the run.")
        }
        let host = HostSample()
        if !request.diagnostic, let last = report.samples.last {
            let gap = host.time - last.time
            guard gap > 0, gap <= 10 else { finish(failure: "The sampling clock did not advance normally.") }
        }
        if report.samples.isEmpty {
            report.observedWarmupSeconds = host.time - warmupStarted
            if !request.diagnostic && !(60...62).contains(host.time - warmupStarted) {
                finish(failure: "The observed warmup was outside 60–62 seconds.")
            }
            samplingDeadline = host.time + request.sampleSeconds
        }
        guard let bytes = host.bytes else { finish(failure: "Could not read the host physical footprint.") }
        guard let children = BenchmarkProcessSample.descendants(of: getpid(), shells: Set(report.shellPIDs)) else {
            finish(failure: "Could not enumerate the benchmark application's descendants.")
        }
        report.samples.append(BenchmarkSample(time: host.time, visible: visibleCount, hostBytes: bytes,
                                              hostCPUSeconds: host.cpuSeconds, processes: children))
        let measuredShells = children.filter { $0.shell && $0.bytes != nil && $0.start != nil }
        guard Set(measuredShells.map(\.pid)) == Set(report.shellPIDs) else {
            finish(failure: "Could not measure every benchmark shell process. See process data in the final sample.")
        }
        if let first = report.samples.first, host.time - first.time >= request.sampleSeconds {
            let overran = !request.diagnostic && host.time - first.time > 65
            finish(failure: overran ? "The observed sample exceeded 65 seconds." : nil)
        }
        let interval = request.diagnostic ? 0.25 : 5.0
        let untilEnd = samplingDeadline - ProcessInfo.processInfo.systemUptime
        // Capture both endpoints, and allow the final timer to run past the first sample's duration boundary.
        DispatchQueue.main.asyncAfter(deadline: .now() + min(interval, max(0.01, untilEnd + 0.01))) { [self] in
            captureSample()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        engine.setApplicationFocused(true)
        refreshPresentation()
    }

    func applicationDidResignActive(_ notification: Notification) {
        engine.setApplicationFocused(false)
        refreshPresentation()
        checkConditions()
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshPresentation() }
    func windowDidResignKey(_ notification: Notification) {
        refreshPresentation()
        checkConditions()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        refreshPresentation()
        checkConditions()
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if monitoringVisibility && !request.diagnostic { finish(failure: "The benchmark window changed displays.") }
    }

    func windowDidMove(_ notification: Notification) { checkConditions() }
    func windowDidResize(_ notification: Notification) { checkConditions() }

    func windowWillClose(_ notification: Notification) {
        finish(failure: "The benchmark window was closed before the run finished.")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        finish(failure: "The benchmark app was closed before the run finished.")
    }

    private func finish(failure: String?) -> Never {
        precondition(!finishing)
        finishing = true
        monitoringVisibility = false
        report.valid = failure == nil && !request.diagnostic
        report.failure = failure
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        window?.delegate = nil
        window?.makeFirstResponder(nil)
        for terminal in terminals {
            terminal.close()
            terminal.removeFromSuperview()
        }
        terminals.removeAll()
        window?.orderOut(nil)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: request.report, options: .withoutOverwriting)
        } catch {
            fputs("Nomoo benchmark: could not write report: \(error)\n", stderr)
            exit(2)
        }
        if let failure {
            fputs("Nomoo benchmark: \(failure)\n", stderr)
            exit(1)
        }
        exit(0)
    }
}

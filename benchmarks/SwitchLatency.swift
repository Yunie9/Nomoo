import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

private enum Marker: String, Codable {
    case magenta, green

    var next: Marker { self == .magenta ? .green : .magenta }

    var ansiColor: String { self == .magenta ? "224;34;190" : "36;212;60" }

    static func classify(red: UInt8, green: UInt8, blue: UInt8) -> Self? {
        let (r, g, b) = (Int(red), Int(green), Int(blue))
        if r > 145 && b > 125 && g + 55 < min(r, b) { return .magenta }
        if g > 145 && max(r, b) + 55 < g { return .green }
        return nil
    }

    static func read(from buffer: CVPixelBuffer) -> Self? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard width >= 20, height >= 20, stride >= 4 * width else { return nil }
        var magenta = 0
        var green = 0
        // The central terminal area excludes the title bar, sidebar and cursor.
        for y in [30, 40, 50, 60, 70] {
            for x in [35, 45, 55, 65, 75] {
                let pixel = bytes + (height * y / 100) * stride + (width * x / 100) * 4
                if pixel[3] < 250 { continue }
                switch classify(red: pixel[2], green: pixel[1], blue: pixel[0]) {
                case .magenta: magenta += 1
                case .green: green += 1
                case nil: break
                }
            }
        }
        if magenta >= 22 { return .magenta }
        if green >= 22 { return .green }
        return nil
    }
}

private struct Trial: Codable {
    let index: Int
    let target: Marker
    let shortcutTicks: UInt64
    let displayTicks: UInt64
    let latencyMs: Double
}

private struct Series {
    let warmups: Int
    let count: Int
    let millisecondsPerTick: Double

    private(set) var trials: [Trial] = []
    private(set) var warmupsCompleted = 0
    private(set) var current: Marker?
    private var pending: (target: Marker, start: UInt64)?
    private var lastDisplayTime: UInt64 = 0

    init(warmups: Int, count: Int, millisecondsPerTick: Double) {
        self.warmups = warmups
        self.count = count
        self.millisecondsPerTick = millisecondsPerTick
    }

    var complete: Bool { trials.count == count && pending == nil }

    var p95: Double? {
        guard complete, count > 0 else { return nil }
        let sorted = trials.map(\.latencyMs).sorted()
        return sorted[Int(ceil(0.95 * Double(count))) - 1]
    }

    mutating func start(target: Marker, at timestamp: UInt64) -> Bool {
        guard !complete, pending == nil, current == target.next, timestamp > lastDisplayTime else { return false }
        pending = (target, timestamp)
        return true
    }

    /// Returns true on the initial stable marker or the first matching target
    /// frame after a shortcut. Stale and in-between frames never finish a trial.
    mutating func observe(_ marker: Marker, displayedAt timestamp: UInt64) -> Bool {
        guard timestamp > lastDisplayTime else { return false }
        lastDisplayTime = timestamp
        if current == nil && pending == nil {
            current = marker
            return true
        }
        guard let pending, pending.target == marker, timestamp >= pending.start else { return false }
        self.pending = nil
        current = marker
        if warmupsCompleted < warmups {
            warmupsCompleted += 1
        } else {
            trials.append(Trial(index: trials.count + 1, target: marker, shortcutTicks: pending.start,
                               displayTicks: timestamp,
                               latencyMs: Double(timestamp - pending.start) * millisecondsPerTick))
        }
        return true
    }
}

private func consoleSessionIsVisible(
    _ session: [String: Any] = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
) -> Bool {
    session[kCGSessionOnConsoleKey] as? Bool == true &&
        session[kCGSessionLoginDoneKey] as? Bool == true &&
        session["CGSSessionScreenIsLocked"] as? Bool != true
}

private func accessFailure(unlockedConsole: Bool, displayAsleep: Bool, captureAllowed: Bool) -> String? {
    if !unlockedConsole || displayAsleep { return "display_session_locked_or_asleep" }
    if !captureAllowed { return "screen_capture_permission_required" }
    return nil
}

private struct Report: Encodable {
    let status: String
    var reason: String?
    let measurement = "appkit_menu_shortcut_to_first_matching_sck_window_frame"
    var displayID: CGDirectDisplayID?
    var refreshRateHz: Int?
    var warmupsCompleted = 0
    var samples: [Trial] = []
    var p95Ms: Double?
    var meets80msTarget: Bool?

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

private enum Observation {
    case frame(Marker, UInt64)
    case interrupted
}

private final class FrameOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    private let notify: (Observation) -> Void

    init(notify: @escaping (Observation) -> Void) {
        self.notify = notify
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first, let status = info[.status] as? Int,
              let frameStatus = SCFrameStatus(rawValue: status) else { return }
        switch frameStatus {
        case .blank, .suspended, .stopped:
            notify(.interrupted)
        case .complete:
            guard let timestamp = info[.displayTime] as? UInt64,
                  let buffer = sampleBuffer.imageBuffer, let marker = Marker.read(from: buffer) else { return }
            notify(.frame(marker, timestamp))
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        notify(.interrupted)
    }
}

@main
@MainActor
private final class SwitchLatency: NSObject, NSApplicationDelegate {
    private let report: URL
    private var output: FrameOutput?
    private var root: URL?
    private var engine: TerminalEngine?
    private var controller: WorkspaceWindow?
    private var stream: SCStream?
    private var timer: DispatchWorkItem?
    private var displayID: CGDirectDisplayID?
    private var refreshRateHz: Int?
    private var initialFrame: CGRect?
    private var workspaces: [Marker: UUID] = [:]
    private var captureStarted = false
    private var series: Series

    init(report: URL) {
        self.report = report
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        series = Series(warmups: 10, count: 100, millisecondsPerTick: Double(timebase.numer) / Double(timebase.denom) / 1_000_000)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let notifications = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            notifications.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(reason: "display_session_interrupted") }
            }
        }
        scheduleTimeout(after: 10, reason: "capture_did_not_show_initial_marker")
        do {
            try setUpWorkspaces()
        } catch {
            finish(reason: "fixture_setup_failed: \(error.localizedDescription)")
        }
        Task { @MainActor in
            do { try await startCapture() }
            catch { finish(reason: "capture_setup_failed: \(error.localizedDescription)") }
        }
    }

    private func setUpWorkspaces() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomoo-latency-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        root = directory
        var folders: [Marker: URL] = [:]
        for marker in [Marker.magenta, .green] {
            let folder = directory.appendingPathComponent(marker.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let script = """
            set -eu
            for attempt in 1 2 3 4 5 6 7 8 9 10; do
                set -- $(/bin/stty size)
                rows=${1:-0}
                cols=${2:-0}
                if test "$rows" -ge 10 && test "$cols" -ge 20; then break; fi
                /bin/sleep 0.1
            done
            test "$rows" -ge 10 && test "$cols" -ge 20
            printf '\\033[2J\\033[H\\033[?25l\\033[48;2;\(marker.ansiColor)m'
            /usr/bin/awk -v rows="$rows" -v cols="$cols" 'BEGIN {
                for (row = 1; row <= rows; row++) printf "\\033[%d;1H%*s", row, cols - 1, ""
            }'
            printf '\\033[0m\\033[H'
            exec /bin/sleep 600
            """
            try script.write(to: folder.appendingPathComponent("paint.sh"), atomically: true, encoding: .utf8)
            folders[marker] = folder
        }
        guard let firstFolder = folders[.magenta], let secondFolder = folders[.green],
              let config = Bundle.main.url(forResource: "m0", withExtension: "ghostty"),
              let engine = TerminalEngine(configPath: config.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        self.engine = engine
        let first = WorkspaceState(directory: firstFolder, name: "Magenta fixture")
        let controller = WorkspaceWindow(state: WindowState(workspace: first), engine: engine,
                                         socketPath: nil, shellCommand: "/bin/sh ./paint.sh")
        self.controller = controller
        installMenu()
        controller.show()
        NSApp.activate(ignoringOtherApps: true)
        guard let second = controller.newWorkspace(directory: secondFolder, name: "Green fixture") else {
            throw CocoaError(.featureUnsupported)
        }
        workspaces = [.magenta: first.id, .green: second.id]
    }

    private func installMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem())
        menu.items[0].submenu = NSMenu(title: "Nomoo Switch Benchmark")
        let workspaceItem = NSMenuItem()
        let workspaceMenu = NSMenu(title: "Workspace")
        for (title, selector, key) in [
            ("Previous Workspace", #selector(previousWorkspace), "["),
            ("Next Workspace", #selector(nextWorkspace), "]")
        ] {
            let item = workspaceMenu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = [.command, .option]
        }
        workspaceItem.submenu = workspaceMenu
        menu.addItem(workspaceItem)
        NSApp.mainMenu = menu
    }

    @objc private func previousWorkspace() { controller?.stepWorkspace(by: -1) }
    @objc private func nextWorkspace() { controller?.stepWorkspace(by: 1) }

    private func startCapture() async throws {
        guard let window = controller?.window, window.windowNumber > 0,
              let display = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { finish(reason: "fixture_not_on_display") }
        let windowID = CGWindowID(window.windowNumber)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let source = content.windows.first(where: { $0.windowID == windowID && $0.owningApplication?.processID == getpid() }),
              let screen = content.displays.first(where: { $0.displayID == display.uint32Value }),
              screen.frame.contains(source.frame)
        else { finish(reason: "fixture_not_fully_inside_capture_display") }

        displayID = screen.displayID
        refreshRateHz = window.screen?.maximumFramesPerSecond
        initialFrame = window.frame
        guard isVisible() else { finish(reason: "fixture_window_not_visible") }
        let filter = SCContentFilter(display: screen, including: [source])
        let config = SCStreamConfiguration()
        config.streamName = "Nomoo Switch Benchmark"
        config.sourceRect = source.frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        config.width = Int(source.frame.width / 2)
        config.height = Int(source.frame.height / 2)
        config.minimumFrameInterval = .zero
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 4
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsDisplay = true
        let output = FrameOutput { [weak self] observation in
            DispatchQueue.main.async { self?.observe(observation) }
        }
        self.output = output
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        self.stream = stream
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "dev.nomoo.switch-capture"))
        try await stream.startCapture()

        // Send one unmeasured switch to seed the stream even if the first
        // workspace was idle while ScreenCaptureKit started.
        captureStarted = true
        controller?.stepWorkspace(by: -1)
    }

    private func isVisible() -> Bool {
        guard consoleSessionIsVisible(), let window = controller?.window, let displayID,
              let screenID = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              screenID.uint32Value == displayID, CGDisplayIsAsleep(displayID) == 0,
              window.frame == initialFrame, window.isKeyWindow, NSApp.isActive,
              window.occlusionState.contains(.visible),
              let descriptions = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]],
              let index = descriptions.firstIndex(where: {
                  ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == window.windowNumber
              }),
              let record = descriptions[index][kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: record as CFDictionary)
        else { return false }

        // Metadata only. The stream filter never includes these other windows.
        for description in descriptions[..<index] {
            guard let record = description[kCGWindowBounds as String] as? [String: Any],
                  let other = CGRect(dictionaryRepresentation: record as CFDictionary) else { return false }
            let alpha = (description[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            if alpha > 0 && bounds.intersects(other) { return false }
        }
        return true
    }

    private func observe(_ observation: Observation) {
        guard captureStarted else { return }
        guard case .frame(let marker, let displayTime) = observation else { finish(reason: "capture_interrupted") }
        guard series.current != nil || marker == .magenta else { return }
        guard series.observe(marker, displayedAt: displayTime) else { return }
        guard isVisible(), controller?.state.selectedWorkspace == workspaces[marker],
              let terminal = controller?.activeTerminal, terminal.isHidden == false
        else { finish(reason: "target_window_was_not_visible") }
        timer?.cancel()
        if series.complete { finish() }

        // Let each target present before arming the next independent switch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.dispatchShortcut(toward: marker.next) }
    }

    private func dispatchShortcut(toward target: Marker) {
        let key = target == .magenta ? "[" : "]"
        let keyCode: UInt16 = target == .magenta ? 33 : 30
        guard isVisible(), let controller, let menu = NSApp.mainMenu,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: controller.window.windowNumber, context: nil,
                                           characters: key, charactersIgnoringModifiers: key,
                                           isARepeat: false, keyCode: keyCode)
        else { finish(reason: "shortcut_window_not_visible") }
        guard series.start(target: target, at: mach_absolute_time()),
              menu.performKeyEquivalent(with: event),
              controller.state.selectedWorkspace == workspaces[target]
        else { finish(reason: "shortcut_did_not_select_expected_target") }
        scheduleTimeout(after: 3, reason: "target_frame_not_captured_before_timeout")
    }

    private func scheduleTimeout(after seconds: TimeInterval, reason: String) {
        timer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finish(reason: reason) }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func finish(reason: String? = nil) -> Never {
        let p95 = reason == nil ? series.p95 : nil
        let final = Report(status: reason == nil ? "complete" : "rejected", reason: reason,
                           displayID: displayID, refreshRateHz: refreshRateHz,
                           warmupsCompleted: series.warmupsCompleted, samples: series.trials,
                           p95Ms: p95, meets80msTarget: p95.map { $0 < 80 })
        let code: Int32
        do {
            try final.write(to: report)
            code = reason == nil ? 0 : 2
        } catch {
            fputs("Unable to write switch latency report: \(error)\n", stderr)
            code = 1
        }
        controller?.dispose()
        if let root { try? FileManager.default.removeItem(at: root) }
        exit(code)
    }

    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 2, args[1] == "--self-test" {
            try selfTest()
            print("Switch latency reducer, pixel markers, and rejection gates passed.")
            return
        }
        if args.count == 2, args[1] == "--request-screen-capture" {
            exit(CGRequestScreenCaptureAccess() ? 0 : 2)
        }
        let preflightOnly = args.count == 3 && args[1] == "--preflight"
        guard args.count == 2 || preflightOnly else {
            fputs("Usage: Nomoo [--preflight] REPORT.json | --self-test | --request-screen-capture\n", stderr)
            exit(64)
        }
        let url = URL(fileURLWithPath: args[preflightOnly ? 2 : 1])
        let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        if let reason = accessFailure(unlockedConsole: consoleSessionIsVisible(), displayAsleep: asleep,
                                      captureAllowed: CGPreflightScreenCaptureAccess()) {
            try Report(status: "rejected", reason: reason).write(to: url)
            exit(2)
        }
        if preflightOnly {
            try Report(status: "eligible").write(to: url)
            return
        }
        let app = NSApplication.shared
        let delegate = SwitchLatency(report: url)
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func selfTest() throws {
        var series = Series(warmups: 1, count: 100, millisecondsPerTick: 1)
        guard !series.start(target: .green, at: 1), series.observe(.magenta, displayedAt: 2),
              series.start(target: .green, at: 3),
              !series.observe(.green, displayedAt: 2), !series.observe(.magenta, displayedAt: 4),
              series.observe(.green, displayedAt: 5), series.p95 == nil
        else { throw CocoaError(.featureUnsupported) }
        for index in 1...100 {
            let target: Marker = index.isMultiple(of: 2) ? .green : .magenta
            let start = UInt64(index) * 200
            guard series.start(target: target, at: start),
                  series.observe(target, displayedAt: start + UInt64(index)) else {
                throw CocoaError(.featureUnsupported)
            }
        }
        let console = [kCGSessionOnConsoleKey: true, kCGSessionLoginDoneKey: true]
        var locked = console
        locked["CGSSessionScreenIsLocked"] = true
        guard series.complete, series.p95 == 95,
              !series.start(target: .magenta, at: 50_000),
              Marker.classify(red: 224, green: 34, blue: 190) == .magenta,
              Marker.classify(red: 36, green: 212, blue: 60) == .green,
              Marker.classify(red: 220, green: 220, blue: 220) == nil,
              consoleSessionIsVisible(console), !consoleSessionIsVisible(locked),
              !consoleSessionIsVisible([kCGSessionOnConsoleKey: true]),
              !consoleSessionIsVisible([kCGSessionLoginDoneKey: true]),
              accessFailure(unlockedConsole: false, displayAsleep: false, captureAllowed: true) != nil,
              accessFailure(unlockedConsole: true, displayAsleep: true, captureAllowed: true) != nil,
              accessFailure(unlockedConsole: true, displayAsleep: false, captureAllowed: false) != nil,
              accessFailure(unlockedConsole: true, displayAsleep: false, captureAllowed: true) == nil
        else { throw CocoaError(.featureUnsupported) }

        var image: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 40, 40, kCVPixelFormatType_32BGRA, nil, &image)
        guard status == kCVReturnSuccess, let image,
              CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess else {
            throw CocoaError(.featureUnsupported)
        }
        let stride = CVPixelBufferGetBytesPerRow(image)
        if let bytes = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) {
            for y in 0..<40 {
                for x in 0..<40 {
                    let pixel = bytes + y * stride + x * 4
                    pixel[0] = 190
                    pixel[1] = 34
                    pixel[2] = 224
                    pixel[3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        guard Marker.read(from: image) == .magenta else { throw CocoaError(.featureUnsupported) }
    }
}

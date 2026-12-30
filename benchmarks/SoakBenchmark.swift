import AppKit
import Darwin
import GhosttyKit

private struct SoakPlan: Encodable {
    let diagnostic: Bool
    let cadenceSeconds = 5
    var durationSeconds: Int { diagnostic ? 75 : 28_800 }
    var sampleSeconds: Int { diagnostic ? 5 : 30 }
    var outputLines: Int { durationSeconds / cadenceSeconds }

    enum CodingKeys: CodingKey { case diagnostic, cadenceSeconds, durationSeconds, sampleSeconds, outputLines }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(diagnostic, forKey: .diagnostic)
        try values.encode(cadenceSeconds, forKey: .cadenceSeconds)
        try values.encode(durationSeconds, forKey: .durationSeconds)
        try values.encode(sampleSeconds, forKey: .sampleSeconds)
        try values.encode(outputLines, forKey: .outputLines)
    }
}

@MainActor
private struct SoakPane {
    let workspace: UUID
    let id: UUID
    let terminal: TerminalView

    func hasMarker(_ marker: String) -> Bool {
        terminal.snapshot()?.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == marker
        } == true
    }

    func latestOutputLine() -> Int {
        guard let surface = terminal.surface else { return 0 }
        let start = ghostty_point_s(tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        let end = ghostty_point_s(tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
        var text = ghostty_text_s()
        let selection = ghostty_selection_s(top_left: start, bottom_right: end, rectangle: false)
        guard ghostty_surface_read_text(surface, selection, &text) else { return 0 }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let bytes = text.text else { return 0 }
        let screen = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), as: UTF8.self)
        return Self.outputLines(in: screen).last ?? 0
    }

    static func outputLines(in text: String) -> [Int] {
        let prefix = "SOAK_LINE "
        return text.split(separator: "\n").compactMap { line in
            guard line.hasPrefix(prefix) else { return nil }
            return Int(line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces))
        }
    }
}

private struct SoakIdentity: Encodable {
    let workspace: UUID
    let pane: UUID
    let pid: pid_t
    let start: UInt64
}

private struct SoakLayout: Encodable, Equatable {
    struct Workspace: Encodable, Equatable {
        let id: UUID
        let selectedTab: UUID
        let tabs: [Tab]
    }

    struct Tab: Encodable, Equatable {
        let id: UUID
        let panes: [UUID]
    }

    let selectedWorkspace: UUID
    let workspaces: [Workspace]

    init(state: WindowState) {
        selectedWorkspace = state.selectedWorkspace
        workspaces = state.workspaces.map { workspace in
            Workspace(id: workspace.id, selectedTab: workspace.selectedDesk, tabs: workspace.desks.map {
                Tab(id: $0.id, panes: $0.layout.panes.map(\.id))
            })
        }
    }
}

private struct SoakLayoutFailure: Encodable {
    let expected: SoakLayout
    let observed: SoakLayout
    let presentedPaneIDs: [UUID]
    let recordedAt = Date()
}

private struct SoakMetadata: Encodable {
    let plan: SoakPlan
    let hostPID = getpid()
    let hostStart = BenchmarkProcessSample.processStart(of: getpid())
    let operatingSystem = ProcessInfo.processInfo.operatingSystemVersionString
    let physicalMemory = ProcessInfo.processInfo.physicalMemory
    let config: String
    let startedAt: Date
    let selectedWorkspace: UUID
    let panes: [SoakIdentity]
}

private struct SoakSample: Encodable {
    let recordedAt: Date
    let wallSeconds: Double
    let uptimeSeconds: Double
    let hostBytes: UInt64
    let hostCPUSeconds: Double
    let hostIntervalCPUPercent: Double?
    let children: [BenchmarkProcessSample]
    let presentedPanes: Int
    let presentedPaneIDs: [UUID]
    let selectedWorkspace: UUID
    let windowOcclusionVisible: Bool
    let windowKey: Bool
    let displayAsleep: Bool
    let displaySessionLocked: Bool?
    let systemMemoryPressureLevel: Int32?
    let latestLines: [Int]
}

private struct SoakProgress: Encodable {
    let status: String
    let reason: String?
    let sampleCount: Int
    let elapsedUptimeSeconds: Double
    let elapsedWallSeconds: Double
    let hiddenPanes: Int
    let hiddenPanesWithOutput: Int
    let continuouslyHiddenOutputSpanSeconds: Double
    let blockedLayoutActions: Int
    let eightHourSoakComplete: Bool
    let verifiedOutputLinesPerPane: Int?
    let releasedSurfaces: Int?
    let exitedShells: Int?
    let interruptions: [String]
    let updatedAt = Date()
}

@main
@MainActor
private final class SoakBenchmark: NSObject, NSApplicationDelegate {
    private static let workspaceCount = 10
    private static let shellPrompt = "NOMOO_SOAK_READY>"
    private let plan: SoakPlan
    private let output: URL
    private let samples: FileHandle
    private let encoder = JSONEncoder()
    private var root: URL?
    private var engine: TerminalEngine?
    private var controller: WorkspaceWindow?
    private var panes: [SoakPane] = []
    private var identities: [SoakIdentity] = []
    private var expectedLayout: SoakLayout?
    private var hiddenPaneIndices: [Int] = []
    private var blockedLayoutActions = 0
    private var startedAt: Date?
    private var startedUptime: Double?
    private var previousHost: HostSample?
    private var lastSample: SoakSample?
    private var sampleCount = 0
    private var interruptions: [String] = []
    private var firstHiddenOutputUptime: [Int: Double] = [:]
    private var lastHiddenOutputUptime: [Int: Double] = [:]
    private var outputVerified = false
    private var ending = false

    init(plan: SoakPlan, output: URL, samples: FileHandle) {
        self.plan = plan
        self.output = output
        self.samples = samples
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try publish(status: "starting")
            try setUp()
        } catch {
            finish(status: "failed", reason: "Setup: \(error)")
            return
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] event in
                MainActor.assumeIsolated { self?.recordInterruption(event.name.rawValue) }
            }
        }
        waitForShells(until: ProcessInfo.processInfo.systemUptime + 15)
    }

    private func setUp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nomoo-soak-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        self.root = root
        // The timed loop stays in zsh. zselect waits without launching a
        // stream of short-lived helper processes into the resource sample.
        let script = """
        zmodload zsh/zselect || return 1
        printf '\\nSOAK_ARMED %d\\n' "$$"
        for ((i=0; i<200; i++)); do
            [[ -f ./soak-release ]] && break
            zselect -t 10
        done
        [[ -f ./soak-release ]] || return 1
        for ((i=1; i<=\(plan.outputLines); i++)); do
            zselect -t \(plan.cadenceSeconds * 100)
            printf 'SOAK_LINE %d\\n' "$i"
        done
        printf 'SOAK_DONE %d\\n' "$$"
        """
        try script.write(to: root.appendingPathComponent("workload.zsh"), atomically: true, encoding: .utf8)
        guard let config = Bundle.main.url(forResource: "m0", withExtension: "ghostty"),
              let engine = TerminalEngine(configPath: config.path) else { throw CocoaError(.fileNoSuchFile) }
        self.engine = engine
        let first = WorkspaceState(directory: root, name: "Soak 1")
        let shell = "/usr/bin/env -u HISTFILE 'PS1=\(Self.shellPrompt) ' /bin/zsh -f -i"
        let controller = WorkspaceWindow(state: WindowState(workspace: first), engine: engine,
                                         socketPath: nil, shellCommand: shell)
        self.controller = controller
        controller.didClose = { [weak self] in self?.finish(status: "cancelled", reason: "Benchmark window closed.") }
        controller.window.title = "Nomoo Soak Benchmark"
        controller.show()
        NSApp.activate(ignoringOtherApps: true)

        for index in 0..<Self.workspaceCount {
            if index > 0, controller.newWorkspace(directory: root, name: "Soak \(index + 1)") == nil {
                throw CocoaError(.featureUnsupported)
            }
            let workspace = controller.state.selectedWorkspace
            let leftID = controller.focusedPaneID
            guard let left = controller.activeTerminal, let rightID = controller.split(.sideBySide),
                  let right = controller.activeTerminal else { throw CocoaError(.featureUnsupported) }
            panes.append(SoakPane(workspace: workspace, id: leftID, terminal: left))
            panes.append(SoakPane(workspace: workspace, id: rightID, terminal: right))
        }
        expectedLayout = SoakLayout(state: controller.state)
        hiddenPaneIndices = panes.indices.filter { panes[$0].workspace != controller.state.selectedWorkspace }
        // Keep workload membership fixed when this separate window is clicked.
        // The stop file remains available while any shell is running.
        controller.allowClose = { [weak self] in
            guard let self, self.startedAt != nil, !self.ending else { return true }
            self.blockedLayoutActions += 1
            return false
        }
        controller.didChange = { [weak self, weak controller] in
            guard let self, !self.ending, self.startedAt != nil, let controller, let expectedLayout = self.expectedLayout else {
                return
            }
            let observed = SoakLayout(state: controller.state)
            if observed != expectedLayout {
                let shown = self.panes.filter { !$0.terminal.isHidden }.map(\.id)
                self.failLayout(expected: expectedLayout, observed: observed, shown: shown)
            }
        }
    }

    private func waitForShells(until deadline: Double) {
        guard !ending else { return }
        let ready = panes.compactMap { pane -> SoakIdentity? in
            guard pane.terminal.snapshot()?.contains(Self.shellPrompt) == true,
                  let pid = pane.terminal.foregroundPID, BenchmarkProcessSample.processName(of: pid) == "zsh",
                  let start = BenchmarkProcessSample.processStart(of: pid) else { return nil }
            return SoakIdentity(workspace: pane.workspace, pane: pane.id, pid: pid, start: start)
        }
        identities = ready
        if ready.count == panes.count, Set(ready.map(\.pid)).count == panes.count {
            for pane in panes {
                pane.terminal.send("source ./workload.zsh")
                pane.terminal.submit()
            }
            waitForArmed(until: ProcessInfo.processInfo.systemUptime + 15)
        } else if ProcessInfo.processInfo.systemUptime >= deadline {
            finish(status: "failed", reason: "Interactive shells ready: \(ready.count) of \(panes.count).")
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.waitForShells(until: deadline) }
        }
    }

    private func waitForArmed(until deadline: Double) {
        guard !ending else { return }
        let armed = zip(panes, identities).filter {
            $0.0.hasMarker("SOAK_ARMED \($0.1.pid)")
        }.count
        if armed == panes.count, let root, let expectedLayout,
           let config = Bundle.main.url(forResource: "m0", withExtension: "ghostty") {
            do {
                let now = Date()
                try write(SoakMetadata(plan: plan, config: String(contentsOf: config, encoding: .utf8),
                                       startedAt: now, selectedWorkspace: expectedLayout.selectedWorkspace, panes: identities),
                          to: "metadata.json")
                startedAt = now
                startedUptime = ProcessInfo.processInfo.systemUptime
                if plan.diagnostic {
                    controller?.stepWorkspace(by: 1)
                    guard !ending, blockedLayoutActions == 1 else {
                        finish(status: "failed", reason: "The fixed-workspace guard did not veto the diagnostic navigation.")
                        return
                    }
                }
                try Data().write(to: root.appendingPathComponent("soak-release"), options: .atomic)
                sample()
            } catch {
                finish(status: "failed", reason: "Could not release workload: \(error)")
            }
        } else if ProcessInfo.processInfo.systemUptime >= deadline {
            finish(status: "failed", reason: "Workload armed: \(armed) of \(panes.count).")
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.waitForArmed(until: deadline) }
        }
    }

    private func sample() {
        guard !ending, let controller, let expectedLayout, let startedAt, let startedUptime else { return }
        if FileManager.default.fileExists(atPath: output.appendingPathComponent("stop").path) {
            finish(status: "cancelled", reason: "Stop file received.")
            return
        }
        let host = HostSample()
        let now = Date()
        let uptime = host.time - startedUptime
        let wall = now.timeIntervalSince(startedAt)
        if let lastSample, wall - lastSample.wallSeconds > Double(plan.sampleSeconds * 2 + 10) {
            recordInterruption("Sampling gap: \(wall - lastSample.wallSeconds) wall seconds.")
        }
        let observed = SoakLayout(state: controller.state)
        let shown = panes.filter { !$0.terminal.isHidden }.map(\.id)
        let expectedShown = panes.filter { $0.workspace == expectedLayout.selectedWorkspace }.map(\.id)
        guard observed == expectedLayout, shown == expectedShown else {
            failLayout(expected: expectedLayout, observed: observed, shown: shown)
            return
        }
        let shells = Set(identities.map(\.pid))
        guard let bytes = host.bytes, let children = BenchmarkProcessSample.descendants(of: getpid(), shells: shells),
              children.filter(\.shell).count == identities.count,
              identities.allSatisfy({ identity in
                  children.contains { $0.pid == identity.pid && $0.start == identity.start && $0.bytes != nil }
              }) else {
            finish(status: "failed", reason: "Host footprint unavailable or an isolated zsh identity changed.")
            return
        }

        let lines = panes.map { $0.latestOutputLine() }
        for index in hiddenPaneIndices where lines[index] > (lastSample?.latestLines[index] ?? 0) {
            if firstHiddenOutputUptime[index] == nil { firstHiddenOutputUptime[index] = uptime }
            lastHiddenOutputUptime[index] = uptime
        }
        let display = controller.window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let record = SoakSample(recordedAt: now, wallSeconds: wall, uptimeSeconds: uptime, hostBytes: bytes,
                                hostCPUSeconds: host.cpuSeconds, hostIntervalCPUPercent: previousHost.map {
                                    host.cpuPercent(since: $0)
                                }, children: children, presentedPanes: shown.count, presentedPaneIDs: shown,
                                selectedWorkspace: observed.selectedWorkspace,
                                windowOcclusionVisible: controller.window.occlusionState.contains(.visible),
                                windowKey: controller.window.isKeyWindow,
                                displayAsleep: display.map { CGDisplayIsAsleep($0.uint32Value) != 0 } ?? false,
                                displaySessionLocked: session?["CGSSessionScreenIsLocked"] as? Bool,
                                systemMemoryPressureLevel: Self.memoryPressureLevel(),
                                latestLines: lines)
        do {
            var data = try encoder.encode(record)
            data.append(0x0A)
            try samples.write(contentsOf: data)
            try samples.synchronize()
            lastSample = record
            previousHost = host
            sampleCount += 1
            try publish(status: "running")
        } catch {
            finish(status: "failed", reason: "Could not save a live sample: \(error)")
            return
        }
        if uptime >= Double(plan.durationSeconds), lines.allSatisfy({ $0 == plan.outputLines }),
           zip(panes, identities).allSatisfy({
               $0.0.hasMarker("SOAK_DONE \($0.1.pid)")
           }) {
            verifyOutput()
        } else if uptime >= Double(plan.durationSeconds + max(30, plan.durationSeconds / 50)) {
            finish(status: "failed", reason: "A workload missed its final line within the completion window.")
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(plan.sampleSeconds)) { self.sample() }
        }
    }

    private var hiddenOutputSpan: Double {
        hiddenPaneIndices.map { index in
            guard let first = firstHiddenOutputUptime[index], let last = lastHiddenOutputUptime[index] else { return 0 }
            return last - first
        }.min() ?? 0
    }

    private func failLayout(expected: SoakLayout, observed: SoakLayout, shown: [UUID]) {
        do {
            try write(SoakLayoutFailure(expected: expected, observed: observed, presentedPaneIDs: shown),
                      to: "layout-failure.json")
        } catch {
            finish(status: "failed", reason: "Could not save workspace layout mismatch: \(error)")
            return
        }
        let reason: String
        if observed.selectedWorkspace != expected.selectedWorkspace {
            reason = "Selected workspace changed from \(expected.selectedWorkspace) to \(observed.selectedWorkspace)."
        } else if observed != expected {
            reason = "Workspace, tab or pane identities changed. See layout-failure.json."
        } else {
            reason = "Presented pane identities changed. See layout-failure.json."
        }
        finish(status: "failed", reason: reason)
    }

    private static func memoryPressureLevel() -> Int32? {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0,
              size == MemoryLayout.size(ofValue: level) else { return nil }
        return level
    }

    private func verifyOutput() {
        let expected = Array(1...plan.outputLines)
        for (pane, identity) in zip(panes, identities) {
            guard let history = pane.terminal.snapshot(),
                  pane.hasMarker("SOAK_DONE \(identity.pid)"),
                  SoakPane.outputLines(in: history) == expected else {
                finish(status: "failed", reason: "Output sequence incomplete for pane \(pane.id).")
                return
            }
        }
        outputVerified = true
        guard hiddenOutputSpan > 60 else {
            finish(status: "failed", reason: "No strictly greater than 60-second span of sampled hidden output.")
            return
        }
        finish(status: interruptions.isEmpty ? "complete" : "interrupted",
               reason: interruptions.isEmpty ? nil : "The Mac slept or the sampling clock had gaps.")
    }

    private func recordInterruption(_ reason: String) {
        guard !ending, startedAt != nil else { return }
        interruptions.append(reason)
        do { try publish(status: "running") }
        catch { finish(status: "failed", reason: "Could not save interruption: \(error)") }
    }

    private func publish(status: String, reason: String? = nil, surfaces: Int? = nil, shells: Int? = nil) throws {
        let progress = SoakProgress(status: status, reason: reason, sampleCount: sampleCount,
                                    elapsedUptimeSeconds: lastSample?.uptimeSeconds ?? 0,
                                    elapsedWallSeconds: lastSample?.wallSeconds ?? 0, hiddenPanes: hiddenPaneIndices.count,
                                    hiddenPanesWithOutput: lastSample.map { record in
                                        hiddenPaneIndices.filter { record.latestLines[$0] > 0 }.count
                                    } ?? 0,
                                    continuouslyHiddenOutputSpanSeconds: hiddenOutputSpan,
                                    blockedLayoutActions: blockedLayoutActions,
                                    eightHourSoakComplete: status == "complete" && !plan.diagnostic,
                                    verifiedOutputLinesPerPane: outputVerified ? plan.outputLines : nil,
                                    releasedSurfaces: surfaces, exitedShells: shells, interruptions: interruptions)
        try write(progress, to: "progress.json")
    }

    private func write<T: Encodable>(_ value: T, to name: String) throws {
        try encoder.encode(value).write(to: output.appendingPathComponent(name), options: .atomic)
    }

    private func finish(status: String, reason: String?) {
        guard !ending else { return }
        ending = true
        if status == "failed", let first = panes.first, let last = panes.last {
            let tails = [first, last].map { pane in
                "\(pane.id)\n\((pane.terminal.snapshot() ?? "").suffix(800))"
            }
            try? tails.joined(separator: "\n\n").write(to: output.appendingPathComponent("failure-tails.txt"),
                                                         atomically: true, encoding: .utf8)
        }
        controller?.dispose()
        controller?.window.orderOut(nil)
        awaitExit(status: status, reason: reason, deadline: ProcessInfo.processInfo.systemUptime + 10)
    }

    private func awaitExit(status: String, reason: String?, deadline: Double) {
        let exited = identities.filter { identity in
            if kill(identity.pid, 0) == -1, errno == ESRCH { return true }
            return BenchmarkProcessSample.processStart(of: identity.pid).map { $0 != identity.start } ?? false
        }.count
        if exited < identities.count, ProcessInfo.processInfo.systemUptime < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.awaitExit(status: status, reason: reason, deadline: deadline)
            }
            return
        }
        let surfaces = panes.filter { $0.terminal.surface == nil }.count
        let cleaned = exited == identities.count && surfaces == panes.count
        let finalStatus = cleaned ? status : "failed"
        do {
            try samples.close()
            if let root { try FileManager.default.removeItem(at: root) }
            try publish(status: finalStatus, reason: cleaned ? reason : "Surface or shell cleanup failed.",
                        surfaces: surfaces, shells: exited)
        } catch {
            fputs("Nomoo Soak Benchmark: \(error)\n", stderr)
            exit(2)
        }
        exit(finalStatus == "complete" || finalStatus == "cancelled" ? 0 : 1)
    }

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3, args[2] == "--diagnostic" || args[2] == "--eight-hours" else {
            fputs("Usage: Nomoo NEW_OUTPUT_DIRECTORY --diagnostic | --eight-hours\n", stderr)
            exit(64)
        }
        let output = URL(fileURLWithPath: args[1], isDirectory: true)
        guard mkdir(output.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let raw = output.appendingPathComponent("samples.jsonl")
        guard FileManager.default.createFile(atPath: raw.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let samples = try FileHandle(forWritingTo: raw)
        let delegate = SoakBenchmark(plan: SoakPlan(diagnostic: args[2] == "--diagnostic"), output: output, samples: samples)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

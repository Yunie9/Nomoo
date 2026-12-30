import AppKit
import GhosttyKit

// A PID alone is not a stable identity. Never follow a job to a different tty,
// signal a replacement foreground group, or target the host's process group.
struct TerminalJob {
    let pid: pid_t
    let group: UInt32
    let device: UInt32
    let seconds: UInt64
    let micros: UInt64
    let name: String
    let parent: pid_t
    let sessionLeader: Bool

    init?(_ pid: pid_t, device: UInt32) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard pid > 1, pid != getpid(),
              proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.e_tdev == device, info.e_tpgid == info.pbi_pgid, info.pbi_uid == geteuid(),
              info.pbi_pgid > 1, info.pbi_pgid != UInt32(getpgrp()),
              info.pbi_status != SZOMB else { return nil }
        self.pid = pid
        parent = pid_t(bitPattern: info.pbi_ppid)
        sessionLeader = info.pbi_flags & UInt32(PROC_FLAG_SLEADER) != 0
        self.device = device
        group = info.pbi_pgid
        seconds = info.pbi_start_tvsec
        micros = info.pbi_start_tvusec
        name = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    var alive: Bool {
        guard let current = TerminalJob(pid, device: device) else { return false }
        // A child may be reparented while shutting down. Never follow exec or PID reuse.
        return current.group == group && current.seconds == seconds && current.micros == micros && current.name == name
    }

    @MainActor static func foreground(_ view: TerminalView, pid: pid_t) -> Self? {
        guard let surface = view.surface, !ghostty_surface_process_exited(surface) else { return nil }
        let tty = ghostty_surface_tty_name(surface)
        defer { ghostty_string_free(tty) }
        guard let pointer = tty.ptr, tty.len > 0, tty.len < 64 else { return nil }
        let path = String(decoding: UnsafeRawBufferPointer(start: pointer, count: Int(tty.len)), as: UTF8.self)
        var stat = Darwin.stat()
        guard path.hasPrefix("/dev/ttys"), lstat(path, &stat) == 0,
              stat.st_mode & S_IFMT == S_IFCHR else { return nil }
        return Self(pid, device: UInt32(bitPattern: stat.st_rdev))
    }

    @MainActor static func jobs(_ view: TerminalView, foreground: pid_t) -> [Self] {
        // A tty is shared by the shell, its prompt helpers and background jobs.
        // Only the current foreground group is eligible for staged shutdown.
        guard let leader = Self.foreground(view, pid: foreground), leader.group == UInt32(foreground),
              leader.name != "login" else { return [] }
        let device = leader.device
        let shells = ["zsh", "bash", "sh", "fish", "nu", "dash", "tcsh", "ksh"]
        if shells.contains(leader.name) {
            // Never interrupt the login shell. A separate foreground script
            // launched by that shell can still be stopped as a regular job.
            var parent = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: parent))
            guard !leader.sessionLeader, leader.parent > 1,
                  proc_pidinfo(leader.parent, PROC_PIDTBSDINFO, 0, &parent, size) == size,
                  parent.e_tdev == device, parent.pbi_pgid != leader.group,
                  parent.pbi_uid == geteuid(),
                  shells.contains(withUnsafeBytes(of: parent.pbi_comm) {
                      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                  }) else { return [] }
        }
        let count = proc_listpids(UInt32(PROC_PGRP_ONLY), leader.group, nil, 0)
        guard count > 0 else { return [leader] }
        var pids = [pid_t](repeating: 0, count: Int(count) / MemoryLayout<pid_t>.stride + 16)
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_PGRP_ONLY), leader.group, $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0 else { return [leader] }
        let members = pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride).compactMap { pid -> Self? in
            guard pid != foreground, let job = Self(pid, device: device), job.group == leader.group else { return nil }
            return job
        }
        return [leader] + members
    }
}

@MainActor
final class TerminalShutdownCoordinator {
    private struct Session {
        let view: TerminalView
        var jobs: [TerminalJob]
        let foreground: pid_t
    }

    private let targets: [TerminalView]
    private var sessions: [Session]
    private let timeout: TimeInterval
    private let ask: Bool
    private let interactive: Bool
    private let completion: (Bool) -> Void
    private var stage = 0
    private var start = ProcessInfo.processInfo.systemUptime

    static func close(_ views: [TerminalView], preferences: GeneralPreferences, interactive: Bool = true,
                      completion: @escaping (Bool) -> Void) {
        guard !views.contains(where: \.isClosing) else { completion(false); return }
        guard !interactive || preferences.gracefulShutdown else { completion(true); return }
        let coordinator = TerminalShutdownCoordinator(views, preferences, interactive, completion)
        guard !coordinator.sessions.isEmpty else { completion(true); return }
        // Idle siblings also belong to this close. Don't let new input start
        // a different job while another foreground process is exiting.
        for target in views { target.isClosing = true }
        for session in coordinator.sessions {
            if session.view.foregroundPID == session.foreground, session.jobs.first?.alive == true {
                // Some interactive applications consume the first Ctrl+C to
                // clear a draft. Retry once only while the same TUI owns input.
                if coordinator.timeout > 2, let surface = session.view.surface,
                   ghostty_surface_mouse_captured(surface) {
                    Self.after(0.45) { [weak coordinator] in
                        guard let coordinator, coordinator.stage == 0, session.view.isClosing,
                              let current = session.view.surface, current == surface,
                              ghostty_surface_mouse_captured(current),
                              session.view.foregroundPID == session.foreground,
                              session.jobs.first?.alive == true else { return }
                        session.view.interruptJob()
                    }
                }
                session.view.interruptJob()
            }
        }
        coordinator.schedule()
    }

    private init(_ views: [TerminalView], _ preferences: GeneralPreferences, _ interactive: Bool, _ completion: @escaping (Bool) -> Void) {
        targets = views
        timeout = TimeInterval(preferences.shutdownSeconds)
        self.interactive = interactive
        ask = preferences.askBeforeForce
        self.completion = completion
        sessions = views.compactMap { view in
            guard let foreground = view.foregroundPID else { return nil }
            let jobs = TerminalJob.jobs(view, foreground: foreground)
            return jobs.isEmpty ? nil : Session(view: view, jobs: jobs, foreground: foreground)
        }
    }

    // terminateLater enters a nested AppKit loop. The main dispatch queue may
    // already be executing terminate(), so it cannot drive this deadline.
    static func after(_ interval: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: interval, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
    }

    private func schedule() {
        Self.after(0.1) { self.advance() }
    }

    private func advance() {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        for i in sessions.indices {
            sessions[i].jobs.removeAll { !$0.alive }
        }
        let remaining = sessions.filter { !$0.jobs.isEmpty }
        if remaining.isEmpty {
            // Process exit can precede Ghostty consuming the last PTY write.
            // Give all surfaces one shared drain interval, never one per tab.
            Self.after(0.1) { self.finish(true) }
            return
        }
        if elapsed >= 0.3 {
            for session in remaining { session.view.showClosingIndicator() }
        }
        let threshold = [0.3, 0.7, 1.0][stage] * timeout
        guard elapsed >= threshold else { schedule(); return }
        if stage < 2 {
            signal(stage == 0 ? SIGTERM : SIGHUP)
            stage += 1
            schedule()
            return
        }
        // A scripted close must never force-kill or wait for a modal UI decision.
        guard interactive else { finish(false); return }
        if ask {
            let alert = NomooAlert()
            alert.messageText = localized("Some processes are still running")
            alert.informativeText = localized("%d terminal sessions are still busy. Force closing may lose unsaved work. Stopped tasks cannot be resumed.", remaining.count)
            alert.addCancelButton("Keep Open")
            alert.addButton(withTitle: localized("Wait"))
            alert.addButton(withTitle: localized("Force Close")).hasDestructiveAction = true
            switch alert.runModal() {
            case .alertSecondButtonReturn:
                start = ProcessInfo.processInfo.systemUptime
                schedule()
                return
            case .alertThirdButtonReturn: break
            default: finish(false); return
            }
        }
        signal(SIGKILL)
        Self.after(0.15) {
            let stillRunning = self.sessions.contains { $0.jobs.contains(where: \.alive) }
            if stillRunning {
                let alert = NomooAlert()
                alert.messageText = localized("Could not stop all tasks")
                alert.informativeText = localized("The terminal will remain open. Check the running processes before closing again.")
                alert.runModal()
            }
            self.finish(!stillRunning)
        }
    }

    private func signal(_ number: Int32) {
        for session in sessions where session.view.surface != nil {
            for job in session.jobs where job.alive {
                Darwin.kill(job.pid, number)
            }
        }
    }

    private func finish(_ close: Bool) {
        for target in targets {
            target.isClosing = false
            target.hideClosingIndicator()
        }
        completion(close)
    }
}

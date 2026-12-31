import AppKit
import GhosttyKit

// Screen revisions are opaque snapshots of the active grid in this app instance.
// Neither the screen text nor the user's input is retained for polling or retries.
extension NomooCore {
    private struct Receipt {
        let key: String
        let fingerprint: Int
        let payload: Data
        let expires: TimeInterval
    }
    private static var receipts = [Receipt]()

    func terminal(_ q: TerminalRequest) -> AutomationReply {
        var reply = AutomationReply(success:true)
        do {
            guard allowTerminalCLI else {
                throw Failure("DENIED", "Terminal CLI access is off in Settings → General → Privacy.")
            }
            try q.validate()
            if let key = q.requestID {
                let now = ProcessInfo.processInfo.systemUptime
                Self.receipts.removeAll { $0.expires <= now }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                var hash = Hasher()
                try encoder.encode(q).withUnsafeBytes { hash.combine(bytes:$0) }
                let fingerprint = hash.finalize()
                if let previous = Self.receipts.first(where:{ $0.key == key }) {
                    guard previous.fingerprint == fingerprint else { throw Failure("CONFLICT","Request ID already used.") }
                    reply.payload = previous.payload
                    return reply
                }
                let payload = try executeTerminal(q)
                Self.receipts.append(Receipt(key:key, fingerprint:fingerprint, payload:payload, expires:now+60))
                if Self.receipts.count > 256 { Self.receipts.removeFirst() }
                reply.payload = payload
            } else { reply.payload = try executeTerminal(q) }
        } catch let failure as Failure {
            reply.success = false
            reply.code = failure.code
            reply.message = failure.message
        } catch {
            reply.success = false
            reply.code = "INVALID_ARGUMENT"
            reply.message = error.localizedDescription
        }
        return reply
    }

    private func executeTerminal(_ q: TerminalRequest) throws -> Data {
        let gone = Failure("TARGET_GONE","The terminal or its session is no longer available.")
        let caller = q.tab == "self"
        guard let ref = caller ? q.source : q.tab else {
            throw Failure("NO_CONTEXT","Specify --tab ID or run inside Nomoo.")
        }
        guard let id = CoreKind.tab.decode(ref),
              let owner = windows.first(where:{ $0.containsPane(id) }),
              let terminal = owner.terminal(for:id), let surface = terminal.surface,
              let session = terminal.sessionID else { throw gone }
        let sid = CoreKind.session.id(session)
        if caller && (q.session.map({$0 != sid}) == true || q.instance.map({$0 != instance}) == true) { throw gone }
        if let pinned = q.expectedSession, CoreKind.session.decode(pinned) != session { throw gone }
        if terminal.isClosing || (q.action == "spawn" ? owner.shutdownPending : owner.blocksTerminalAccess(id)) {
            throw Failure("BUSY", "Terminal or workspace is busy.")
        }
        if q.action == "spawn" {
            guard let directory = q.cwd, let program = q.executable,
                  FileManager.default.isExecutableFile(atPath:program),
                  WorkspaceState.usableDirectory(URL(fileURLWithPath:directory,isDirectory:true)) else {
                throw Failure("INVALID_ARGUMENT","Working directory or executable unavailable.")
            }
            let launch = try TerminalLaunch(arguments:JSONEncoder().encode(q))
            guard let created = owner.appendTerminal(beside:id, directory:URL(fileURLWithPath:directory,isDirectory:true),
                title:q.title,spawn:launch), let newSession = owner.terminal(for:created)?.sessionID else {
                throw Failure("CONFLICT","Cannot start a terminal. Use the packaged app and a loaded target.")
            }
            let tabID = CoreKind.tab.id(created), newID = CoreKind.session.id(newSession)
            let target = ["id":tabID,"sessionId":newID]
            return try JSONSerialization.data(withJSONObject:["tab":target,"tabId":tabID,"sessionId":newID])
        }

        let grid = ghostty_surface_size(surface)
        var data: [String:Any] = [
            "tabId":CoreKind.tab.id(id), "sessionId":sid, "columns":Int(grid.columns),"rows":Int(grid.rows),
            "exited":ghostty_surface_process_exited(surface)
        ]
        if let code = terminal.launch?.number("result") { data["exitCode"] = code }
        let job = terminal.automationForeground()
        if let job {
            data["foregroundId"] = job.reference
            data["process"] = job.name
            data["pid"] = job.pid
        }
        if let cwd = job.flatMap({ terminal.workingDirectory(of:$0.pid) }) { data["cwd"] = cwd.path }

        let input = TerminalRequest.inputs.contains(q.action)
        if ["read","screen","capture"].contains(q.action) || q.revision != nil {
            guard let text = terminal.snapshot(from:GHOSTTY_POINT_ACTIVE) else { throw Failure("UNSUPPORTED","Cannot read the current screen.") }
            var h = Hasher()
            h.combine(sid)
            h.combine(grid.rows)
            h.combine(grid.columns)
            h.combine(job?.reference)
            let bytes = text.utf8
            if bytes.withContiguousStorageIfAvailable({ h.combine(bytes:UnsafeRawBufferPointer($0)) }) == nil {
                h.combine(text)
            }
            let revision = String(UInt(bitPattern:h.finalize()),radix:16)
            if let expected = q.revision, expected != revision { throw Failure("CONFLICT","The terminal screen changed.") }
            data["screenRevision"] = revision
            if !input {
                var output = text
                var truncated = false
                if let tail = q.tail {
                    let snapshot = tail > Int(grid.rows) ? terminal.snapshot() ?? text : text
                    var lines = 0
                    output = snapshot
                    for index in snapshot.utf8.indices.reversed() where snapshot.utf8[index] == 10 {
                        lines += 1
                        if lines == tail {
                            output = String(snapshot[snapshot.utf8.index(after:index)...])
                            truncated = true
                            break
                        }
                    }
                }
                data["text"] = output
                data["truncated"] = truncated
                data["cursor"] = NSNull()
                data["alternateScreen"] = NSNull()
            }
        } else if q.action == "selection" {
            data["text"] = terminal.selectionText() ?? ""
        }
        if input {
            guard let job, q.expectedSession != nil, q.foreground == job.reference, job.alive else {
                throw Failure("CONFLICT","The foreground process changed or could not be verified.")
            }
            guard !terminal.hasMarkedText(),
                  ProcessInfo.processInfo.systemUptime - terminal.lastLocalInput > 0.25 else {
                throw Failure("BUSY","Local keyboard input in progress.")
            }
            data["dispatched"] = try terminal.dispatch(q, surface:surface, job:job)
        }
        return try JSONSerialization.data(withJSONObject:data)
    }
}

private extension TerminalLaunch {
    func number(_ name: String) -> Int32? {
        let path = directory.appendingPathComponent(name).path
        let fd = open(path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var bytes = [UInt8](repeating:0,count:16)
        let length = Darwin.read(fd,&bytes,bytes.count)
        guard length > 0 else { return nil }
        return Int32(String(decoding:bytes.prefix(length),as:UTF8.self))
    }
}

private extension TerminalJob {
    var reference: String { "fg_\(device)_\(pid)_\(seconds)_\(micros)_\(name)" }
}

private extension TerminalView {
    func automationForeground() -> TerminalJob? {
        guard let leader = foregroundPID, let job = TerminalJob.foreground(self,pid:leader),
              job.name != "login" else { return nil }
        if let launch, job.name == "nomoo" {
            guard let pid = launch.number("pid"), let child = TerminalJob(pid,device:job.device),
                  child.parent == leader, child.group == job.group else { return nil }
            return child
        }
        return job
    }

    func dispatch(_ q: TerminalRequest, surface: ghostty_surface_t, job: TerminalJob) throws -> Int {
        var names = q.arguments
        if q.action == "submit" || q.submit { names.append("Enter") }
        if q.action == "interrupt" { names.append("Ctrl+C") }
        if q.action == "eof" { names.append("Ctrl+D") }
        func withKeyText(_ event: ghostty_input_key_s, _ apply: (ghostty_input_key_s) -> Bool) -> Bool {
            guard event.unshifted_codepoint == 32 else { return apply(event) }
            return " ".withCString { pointer in
                var key = event
                key.text = pointer
                return apply(key)
            }
        }
        let keys: [ghostty_input_key_s] = try names.map { name in
            guard let key = TerminalRequest.key(name) else { throw NomooCore.Failure("INVALID_ARGUMENT","Invalid terminal key.") }
            var event = ghostty_input_key_s()
            event.action = GHOSTTY_ACTION_PRESS
            event.keycode = key.code
            event.unshifted_codepoint = key.character
            if key.modifiers.contains("ctrl") { event.mods.rawValue |= GHOSTTY_MODS_CTRL.rawValue }
            if key.modifiers.contains("alt") { event.mods.rawValue |= GHOSTTY_MODS_ALT.rawValue }
            if key.modifiers.contains("shift") { event.mods.rawValue |= GHOSTTY_MODS_SHIFT.rawValue }
            var flags = ghostty_binding_flags_e(rawValue:0)
            guard !withKeyText(event, { ghostty_surface_key_is_binding(surface,$0,&flags) }) else {
                throw NomooCore.Failure("CONFLICT","A key is bound to a Ghostty action.")
            }
            return event
        }
        var count = 0
        if let text = q.text {
            if q.action == "paste" { send(text) }
            else {
                var event = ghostty_input_key_s()
                event.action = GHOSTTY_ACTION_PRESS
                event.keycode = 0
                let delivered = text.withCString { pointer in
                    event.text = pointer
                    var flags = ghostty_binding_flags_e(rawValue:0)
                    return !ghostty_surface_key_is_binding(surface,event,&flags) && ghostty_surface_key(surface,event)
                }
                guard delivered else { throw NomooCore.Failure("CONFLICT","Terminal rejected text input.") }
            }
            count += 1
        }
        for var event in keys {
            guard job.alive, !ghostty_surface_process_exited(surface),
                  withKeyText(event, { ghostty_surface_key(surface,$0) }) else {
                throw NomooCore.Failure("CONFLICT","Input stopped after \(count) dispatched steps. Check the target before retrying.")
            }
            event.action = GHOSTTY_ACTION_RELEASE
            _ = ghostty_surface_key(surface,event)
            count += 1
        }
        return count
    }
}

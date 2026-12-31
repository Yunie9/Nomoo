import AppKit

// A window owns one close at a time. Modal alerts can re-enter AppKit, and a
// graceful shutdown can finish much later, after a newer editor message.
@MainActor
final class WorkspaceClosure {
    private enum Phase: Equatable { case idle, reviewing, removing, archiving(UUID), window, closed }
    private var phase = Phase.idle
    var pending: Bool { phase != .idle }
    var closingWindow: Bool { phase == .window || phase == .closed }
    var closed: Bool { phase == .closed }

    func setClosingWindow(_ value: Bool) {
        phase = value ? .window : .idle
    }

    func finish() { phase = .closed }

    typealias Checkpoint = (@escaping WorkspaceCheckpoints.WriteCompletion) -> Void

    var archivingWorkspace: UUID? {
        guard case .archiving(let id) = phase else { return nil }
        return id
    }

    typealias ArchiveCompletion = @MainActor (Result<WindowState, Error>) -> Void

    func archive(workspace: UUID, operation: (@escaping ArchiveCompletion) -> Void,
                 completion: @escaping ArchiveCompletion) {
        guard !pending else { completion(.failure(CocoaError(.userCancelled))); return }
        phase = .archiving(workspace)
        operation { [self] result in
            guard phase == .archiving(workspace) else { completion(.failure(CocoaError(.userCancelled))); return }
            phase = .idle
            completion(result)
        }
    }

    func remove(_ ids: [UUID], in owner: WorkspaceWindow, interactive: Bool,
                checkpoint: Checkpoint?,
                beforeStop: @escaping () -> Bool,
                completion: @escaping (Review?) -> Void) {
        guard !pending, !ids.isEmpty else { completion(nil); return }
        phase = .removing
        func finishRemoval(_ approved: Review?) {
            if !closed { phase = .idle }
            completion(approved)
        }
        func drain(_ next: @escaping () -> Void) {
            let documents = owner.editorDocuments(ids)
            let waitingForSave = documents.contains(where: \.isSaving)
            FileEditorInput.drain(documents) { [self] ok in
                guard ok, phase == .removing else {
                    if interactive && !closed && !waitingForSave { FileEditorInput.reportFailure(in: owner.window) }
                    finishRemoval(nil)
                    return
                }
                next()
            }
        }
        func reviewAfterCheckpoint() {
            drain {
                owner.reviewDocuments(ids, interactive: interactive) { [self] review in
                    guard phase == .removing, let review,
                          owner.accepts(review, ids: ids, interactive: interactive), beforeStop() else {
                        finishRemoval(nil)
                        return
                    }
                    let terminals = ids.compactMap { owner.terminal(for: $0) }
                    // A save prompt for one editor can outlive the last message
                    // from a different editor, even when there is no PTY to stop.
                    TerminalShutdownCoordinator.close(terminals, preferences: owner.general, interactive: interactive) { ok in
                        guard ok, self.phase == .removing else { finishRemoval(nil); return }
                        drain {
                            finishRemoval(owner.accepts(review, ids: ids, interactive: interactive) ? review : nil)
                        }
                    }
                }
            }
        }
        // Reserve the window before yielding. Review editor input and job
        // identities after the write, immediately before interrupting tasks.
        guard let checkpoint else { reviewAfterCheckpoint(); return }
        checkpoint { [self] result in
            guard phase == .removing, case .success = result else { finishRemoval(nil); return }
            reviewAfterCheckpoint()
        }
    }

    func close(_ owner: WorkspaceWindow) {
        guard !pending else { return }
        phase = .reviewing
        guard confirmClose(owner.needsCloseConfirmation || !owner.archived.isEmpty), !closed else {
            if !closed { phase = .idle }
            return
        }
        owner.closeFilePanel { [self] allowed in
            guard phase == .reviewing else { return }
            guard allowed else { phase = .idle; return }
            owner.setClosingWindow(true)
            let documents = owner.editorDocuments()
            let waitingForSave = documents.contains(where: \.isSaving)
            FileEditorInput.drain(documents) { [self] ok in
                guard phase == .window else { return }
                guard ok else {
                    owner.setClosingWindow(false)
                    if !waitingForSave { FileEditorInput.reportFailure(in: owner.window) }
                    return
                }
                owner.reviewDocuments { review in
                    guard self.phase == .window else { return }
                    guard let review, owner.accepts(review) else {
                        owner.setClosingWindow(false)
                        return
                    }
                    self.checkpoint(owner, review: review, final: false) {
                        self.stopWindow(owner, review: review)
                    }
                }
            }
        }
    }

    // A background write can outlive a WebKit edit or composition. Recheck
    // the reviewed drafts before interrupting jobs and before removing views.
    private func checkpoint(_ owner: WorkspaceWindow, review: Review, final: Bool,
                            proceed: @escaping () -> Void) {
        guard let save = owner.checkpointWindow else { proceed(); return }
        save(final) { [self] saved in
            guard phase == .window else { return }
            guard saved else { owner.setClosingWindow(false); return }
            FileEditorInput.drain(owner.editorDocuments()) { [self] ready in
                guard phase == .window else { return }
                guard ready, owner.accepts(review) else {
                    owner.setClosingWindow(false)
                    return
                }
                proceed()
            }
        }
    }

    private func stopWindow(_ owner: WorkspaceWindow, review: Review) {
        TerminalShutdownCoordinator.close(owner.terminalViews, preferences: owner.general) { [weak owner] ok in
            guard let owner, self.phase == .window else { return }
            guard ok, owner.accepts(review) else { owner.setClosingWindow(false); return }
            self.checkpoint(owner, review: review, final: true) {
                owner.commitClose(interactive: true, review: review) { saved in
                    guard saved else { owner.setClosingWindow(false); return }
                    owner.window.close()
                }
            }
        }
    }

    // A discard decision applies only to the exact draft the user reviewed.
    // Keeping the String value is copy-on-write, and clean files cost nothing.
    @MainActor
    struct Review {
        private var discarded: [UUID: String] = [:]

        static func collect(_ readers: [UUID: NSView], ids: [UUID]?, interactive: Bool,
                            completion: @escaping (Review?) -> Void) {
            var review = Review()
            var remaining = (ids ?? Array(readers.keys)).makeIterator()
            func next() {
                while let id = remaining.next() {
                    guard let document = readers[id] as? DocumentPane else { continue }
                    guard !document.isSaving else { completion(nil); return }
                    guard document.dirty else { continue }
                    guard interactive else { completion(nil); return }
                    let draft = document.draft
                    document.allowClose { allowed in
                        guard allowed else { completion(nil); return }
                        if document.dirty { review.discarded[id] = draft }
                        next()
                    }
                    return
                }
                completion(review)
            }
            next()
        }

        func accepts(_ readers: [UUID: NSView], ids: [UUID]?, alertWindow: NSWindow?) -> Bool {
            for id in ids ?? Array(readers.keys) {
                guard let document = readers[id] as? DocumentPane else { continue }
                if !document.isSaving && (!document.dirty || discarded[id]?.utf8.elementsEqual(document.draft.utf8) == true) {
                    continue
                }
                if let window = alertWindow, window.attachedSheet == nil {
                    let alert = NomooAlert()
                    alert.messageText = localized("Close canceled")
                    alert.addCancelButton("Keep Open")
                    alert.informativeText = localized("“%@” changed while tasks were stopping. Your edits are still open.", document.fileURL.lastPathComponent)
                    alert.beginSheetModal(for: window)
                }
                return false
            }
            return true
        }
    }

    func confirmRemoval(_ verb: String, name: String, detail: String, commandW: Bool = false) -> Bool {
        guard !pending else { return false }
        phase = .reviewing
        defer { if !closed { phase = .idle } }
        let alert = NomooAlert()
        alert.messageText = localized("%@ “%@”?", verb, name)
        alert.informativeText = detail
        alert.handlesRepeatedClose = commandW
        alert.confirmationActions = commandW ? ["closeFocusedItem","confirm"] : ["confirm"]
        let accept = alert.addButton(withTitle: verb)
        accept.keyEquivalent = "\r"
        accept.toolTip = commandW
            ? NomooShortcuts.tooltip(verb, "confirm", "closeFocusedItem", fixed:["↩"])
            : NomooShortcuts.tooltip(verb, "confirm", fixed:["↩"])
        alert.addCancelButton("Cancel")
        let openedAt = ProcessInfo.processInfo.systemUptime
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard NSApp.modalWindow === alert.window else { return event }
            // The modal event loop can drain keys queued for the parent or a previous alert.
            // Consume them before AppKit can invoke a default button or key equivalent.
            guard event.window === alert.window, event.timestamp >= openedAt else { return nil }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let enter = flags.isEmpty && (event.keyCode == 36 || event.keyCode == 76)
            let id = NomooShortcuts.action(event)
            let confirmW = id == "confirm" || (commandW && id == "closeFocusedItem")
            guard enter || confirmW else { return event }
            guard !event.isARepeat, alert.window.isKeyWindow else { return nil }
            accept.performClick(nil)
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmClose(_ needed: Bool) -> Bool {
        guard needed else { return true }
        let alert = NomooAlert()
        alert.messageText = localized("Close running sessions?")
        alert.informativeText = localized("All sessions in this window, including archived workspaces, will stop.")
        alert.addCancelButton("Keep Open")
        alert.addButton(withTitle: localized("Close Sessions"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}

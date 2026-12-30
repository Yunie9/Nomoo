import AppKit

// AppKit may run nested event loops during any confirmation. Keep a single
// quit attempt in flight from the first prompt until the final reply.
@MainActor
final class ApplicationTermination {
    private(set) var inProgress = false
    private enum Decision { case keepOpen, saved, retry, quitAnyway }

    func request(_ sender: NSApplication, windows: [WorkspaceWindow], panels: [FileToolsController],
                 checkpoints: WorkspaceCheckpoints, general: GeneralPreferences, canSave: Bool,
                 testMode: Bool, stillCurrent: @escaping () -> Bool) -> NSApplication.TerminateReply {
        guard !inProgress, !windows.contains(where: \.shutdownPending) else { return .terminateCancel }
        inProgress = true
        if !testMode && windows.contains(where: \.hasRunningSessions)
            && !confirmQuit(canSave: canSave, general: general) {
            inProgress = false
            return .terminateCancel
        }
        guard stillCurrent(), !windows.contains(where: \.shutdownPending) else {
            inProgress = false
            return .terminateCancel
        }

        checkpoints.pause()
        windows.forEach { $0.setClosingWindow(true) }
        func reply(_ ready: Bool) {
            if !ready {
                inProgress = false
                windows.forEach { $0.setClosingWindow(false) }
                checkpoints.resume()
            }
            sender.reply(toApplicationShouldTerminate: ready)
        }

        let documents = windows.flatMap { $0.editorDocuments() }
        let waitingForSave = documents.contains(where: \.isSaving)
        FileEditorInput.drain(documents) { [self] ok in
            // Even an empty batch may complete synchronously. AppKit must
            // receive terminateLater before we start a nested review or reply.
            TerminalShutdownCoordinator.after(0.001) {
                guard ok, stillCurrent() else {
                    reply(false)
                    if !ok && !testMode && !waitingForSave { FileEditorInput.reportFailure(in: windows.first?.window) }
                    return
                }
                self.reviewAndStop(windows, panels: panels, checkpoints: checkpoints, general: general,
                                   testMode: testMode, stillCurrent: stillCurrent, reply: reply)
            }
        }
        return .terminateLater
    }

    private func reviewAndStop(_ windows: [WorkspaceWindow], panels: [FileToolsController],
                               checkpoints: WorkspaceCheckpoints, general: GeneralPreferences,
                               testMode: Bool, stillCurrent: @escaping () -> Bool,
                               reply: @escaping (Bool) -> Void) {
        var reviews = [WorkspaceWindow.CloseReview]()
        var remainingPanels = panels.makeIterator()

        func approved() -> Bool {
            stillCurrent() && !panels.contains(where: \.isOpen)
                && zip(windows, reviews).allSatisfy { $0.accepts($1) }
        }

        func reviewNext() {
            guard stillCurrent() else { reply(false); return }
            if reviews.count < windows.count {
                windows[reviews.count].reviewDocuments { review in
                    guard let review else { reply(false); return }
                    reviews.append(review)
                    reviewNext()
                }
                return
            }
            while let panel = remainingPanels.next() {
                guard panel.isOpen else { continue }
                panel.closeIfAllowed { ok in
                    if ok { reviewNext() } else { reply(false) }
                }
                return
            }
            guard approved() else { reply(false); return }
            stop(windows, checkpoints: checkpoints, general: general, testMode: testMode,
                 approved: approved, reply: reply)
        }
        reviewNext()
    }

    private func stop(_ windows: [WorkspaceWindow], checkpoints: WorkspaceCheckpoints,
                      general: GeneralPreferences, testMode: Bool,
                      approved: @escaping () -> Bool, reply: @escaping (Bool) -> Void) {
        func prepare() {
            checkpoints.prepareForQuit(windows) { [self] result in
                guard approved() else { reply(false); return }
                let decision = self.decision(result, final: false, testMode: testMode)
                switch decision {
                case .keepOpen: reply(false)
                case .retry: prepare()
                case .saved, .quitAnyway:
                    guard approved() else { reply(false); return }
                    TerminalShutdownCoordinator.close(windows.flatMap(\.terminalViews), preferences: general) { ok in
                        guard ok, approved() else { reply(false); return }
                        saveFinalOutput(allowFailure: decision == .quitAnyway)
                    }
                }
            }
        }

        // Retry only the write that failed. A retry here must never send another
        // interrupt, and quitting anyway still attempts every terminal.
        func saveFinalOutput(allowFailure: Bool, retrying: Set<UUID>? = nil) {
            checkpoints.saveQuitOutput(windows, retrying: retrying) { [self] result, failed in
                guard approved() else { reply(false); return }
                if allowFailure {
                    if case .failure(let error) = result { NSLog("Nomoo: %@", error.localizedDescription) }
                    reply(true)
                    return
                }
                switch self.decision(result, final: true, testMode: testMode) {
                case .keepOpen: reply(false)
                case .retry: saveFinalOutput(allowFailure: false, retrying: failed)
                case .saved, .quitAnyway: reply(approved())
                }
            }
        }
        prepare()
    }

    private func decision(_ result: Result<Void, Error>, final: Bool, testMode: Bool) -> Decision {
        guard case .failure(let error) = result else { return .saved }
        if testMode {
            fputs("Nomoo: quit canceled. \(error.localizedDescription)\n", stderr)
            return .keepOpen
        }
        let alert = NomooAlert()
        alert.messageText = localized(final ? "Could not save the final terminal output" : "Could not save all sessions")
        let detail = final
            ? localized("Keep Nomoo open to preserve the latest output. Tasks that stopped cannot be resumed.")
            : localized("Check available space and folder permissions. Quitting now may lose recent changes.")
        alert.informativeText = "\(detail)\n\n\(error.localizedDescription)"
        alert.addCancelButton("Keep Open")
        alert.addButton(withTitle: localized("Retry"))
        alert.addButton(withTitle: localized("Quit Anyway")).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertSecondButtonReturn: return .retry
        case .alertThirdButtonReturn: return .quitAnyway
        default: return .keepOpen
        }
    }

    private func confirmQuit(canSave: Bool, general: GeneralPreferences) -> Bool {
        let alert = NomooAlert()
        alert.messageText = localized("Quit Nomoo and stop running sessions?")
        if !canSave {
            alert.informativeText = localized("Running tasks, including archived sessions, will stop. This window layout and terminal output cannot be saved.")
        } else if general.privacy.saveTerminalOutput {
            alert.informativeText = localized("Running tasks, including archived sessions, will stop. Layouts and recent output will be saved.")
        } else {
            alert.informativeText = localized("Running tasks, including archived sessions, will stop. Layouts will be saved. Terminal output saving is off.")
        }
        if let key = NomooShortcuts.current["terminate"], !key.isEmpty {
            alert.informativeText += " " + localized("Press %@ again to quit.",NomooShortcuts.display(key))
        }
        alert.addCancelButton("Keep Open")
        let quit = alert.addButton(withTitle: localized("Quit Nomoo"))
        quit.toolTip = NomooShortcuts.tooltip(quit.title, "terminate")
        if let item = ShortcutHint.Item.binding("terminate", "") {
            ShortcutHint.decorate(quit, keys: [item.key])
        }
        let openedAt = ProcessInfo.processInfo.systemUptime
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard NSApp.modalWindow === alert.window else { return event }
            guard NomooShortcuts.action(event) == "terminate" else { return event }
            guard !event.isARepeat, event.timestamp >= openedAt,
                  event.window === alert.window, alert.window.isKeyWindow else { return nil }
            quit.performClick(nil)
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        return alert.runModal() == .alertSecondButtonReturn
    }
}

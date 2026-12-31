import AppKit

// The app owns the windows. This coordinator decides when to capture them,
// which histories belong to a transaction and when a write may be retried.
@MainActor
final class WorkspaceCheckpoints {
    private let persistence: WorkspacePersistence
    private let windows: () -> [WorkspaceWindow]
    private let report: (StorageIssue, Error) -> Void
    private var reportedIssue: StorageIssue?
    private var pendingSave: DispatchWorkItem?
    private var retry: DispatchWorkItem?
    private var paused = false

    init(persistence: WorkspacePersistence, windows: @escaping () -> [WorkspaceWindow],
         report: @escaping (StorageIssue, Error) -> Void) {
        self.persistence = persistence
        self.windows = windows
        self.report = report
    }

    func scheduleSave() {
        guard persistence.canSave, !paused else { return }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.autosave() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func pause() {
        paused = true
        pendingSave?.cancel()
        pendingSave = nil
        retry?.cancel()
        retry = nil
    }

    func resume() {
        paused = false
        scheduleSave()
    }

    private func autosave(isRetry: Bool = false) {
        guard !paused else { return }
        pendingSave?.cancel()
        pendingSave = nil
        persistence.autosave(snapshot: { [weak self] in
            guard let self, !self.paused else { return nil }
            return self.windows().map { $0.snapshot() }
        }) { [weak self] result in
            guard let self, !self.paused else { return }
            // A later change may already have started a new debounce timer.
            guard case .failure(let error) = result else { saved(); return }
            if isRetry { failed(.save, error); return }
            guard reportedIssue != .save, retry == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                self?.retry = nil
                self?.autosave(isRetry: true)
            }
            retry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        }
    }

    func failed(_ issue: StorageIssue, _ error: Error) {
        guard reportedIssue != issue else { return }
        reportedIssue = issue
        report(issue, error)
    }

    private func saved() {
        retry?.cancel()
        retry = nil
        if let error = persistence.maintenanceError { failed(.cleanup, error) }
        else { reportedIssue = nil }
    }

    private func snapshots(replacing next: WindowState) -> [WindowState] {
        windows().map { $0.state.id == next.id ? next : $0.snapshot() }
    }

    func checkpointBeforeStop(deleting: UUID? = nil, _ completion: @escaping WriteCompletion) {
        persistence.checkpoint(windows().map { $0.snapshot() }, deleting: deleting) { completion($0) }
    }

    func saveRemoval(_ next: WindowState, retiring histories: Set<UUID>,
                     review: @escaping WorkspacePersistence.Review, completion: @escaping WriteCompletion) {
        let states = snapshots(replacing: next)
        guard states.contains(where: { $0.id == next.id }) else {
            completion(.failure(CocoaError(.fileWriteUnknown)))
            return
        }
        persistence.remove(from: states, retiring: histories, review: review,
                           completion: afterLayoutChange(completion))
    }

    func checkpointArchive(_ workspace: WorkspaceState, in owner: WorkspaceWindow,
                           completion: @escaping WriteCompletion) {
        guard persistence.canSave else { completion(.failure(CocoaError(.fileWriteNoPermission))); return }
        writeOutput(owner.historyTargets(in: [workspace])) { result, _ in completion(result) }
    }

    func archive(_ workspace: WorkspaceState, before: WindowState, next: WindowState,
                 completion: @escaping WriteCompletion) {
        // A different window may already be stopping jobs for a durable close.
        guard !windows().contains(where: { $0.state.id != before.id && $0.shutdownPending }) else {
            completion(.failure(CocoaError(.userCancelled)))
            return
        }
        persistence.archive(snapshots(replacing: before), replacing: next, workspace: workspace,
                            completion: afterLayoutChange(completion))
    }

    func reopen(_ id: UUID, in next: WindowState, completion: @escaping WriteCompletion) {
        let states = windows().isEmpty ? [next] : snapshots(replacing: next)
        persistence.reopen(id, in: states, completion: afterLayoutChange(completion))
    }

    func delete(_ id: UUID, completion: @escaping WriteCompletion) {
        persistence.delete(id, keeping: windows().map { $0.snapshot() }, completion: afterLayoutChange(completion))
    }

    private func afterLayoutChange(_ apply: @escaping WriteCompletion) -> WorkspacePersistence.Completion {
        { [self] result in
            apply(result)
            // Never cancel newer edits. A failed transaction can supersede an
            // earlier autosave before its first successful write.
            switch result {
            case .success: saved()
            case .failure: scheduleSave()
            }
        }
    }

    typealias WriteCompletion = @MainActor (Result<Void, Error>) -> Void

    // AppKit is waiting for terminateLater. Capture UI state here, then let
    // the persistence queue finish the pre-interrupt layout before histories.
    func prepareForQuit(_ closing: [WorkspaceWindow], completion: @escaping WriteCompletion) {
        guard persistence.canSave else { completion(.success(())); return }
        let archives = closing.flatMap { $0.archived.values.map($0.snapshotWorkspace) }
        persistence.checkpoint(closing.map { $0.snapshot() }, archives: archives) { [self] result in
            guard case .success = result else { completion(result); return }
            saved()
            saveQuitOutput(closing) { result, _ in completion(result) }
        }
    }

    // Only the main actor may read Ghostty surfaces. Wait for one output to
    // be written before capturing the next, so memory is independent of the
    // number of scrollback buffers. Continue after an individual failure.
    func saveQuitOutput(_ closing: [WorkspaceWindow], retrying: Set<UUID>? = nil,
                        completion: @escaping @MainActor (Result<Void, Error>, Set<UUID>) -> Void) {
        guard persistence.canSave else { completion(.success(()), []); return }
        writeOutput(closing.flatMap { $0.historyTargets(includeActive: true) },
                    retrying: retrying, completion: completion)
    }

    private func writeOutput(_ snapshots: [WorkspaceWindow.HistoryTarget], retrying: Set<UUID>? = nil,
                             completion: @escaping @MainActor (Result<Void, Error>, Set<UUID>) -> Void) {
        var targets = snapshots.makeIterator()
        var failure: Error?
        var failed = Set<UUID>()
        func record(_ error: Error, _ id: UUID) {
            failure = failure ?? error
            failed.insert(id)
        }
        func advance() {
            while let target = targets.next() {
                if let retrying, !retrying.contains(target.id) { continue }
                do {
                    guard let capture = try target.terminal.captureForCheckpoint() else { continue }
                    persistence.writeHistory(capture, id: target.id, fallback: { target.terminal.snapshot() }) { result in
                        if case .failure(let error) = result { record(error, target.id) }
                        advance()
                    }
                    return
                } catch { record(error, target.id) }
            }
            if let failure { completion(.failure(failure), failed) }
            else { completion(.success(()), []) }
        }
        advance()
    }

    // Closing one window intentionally discards its active sessions. Its
    // membership commit must remain ordered with edits in all other windows.
    func checkpointWindow(_ owner: WorkspaceWindow, final: Bool, completion: @escaping WriteCompletion) {
        guard persistence.canSave else { completion(.success(())); return }
        let targets = owner.historyTargets(includeActive: false)
        func saveOutput() {
            writeOutput(targets) { result, _ in completion(result) }
        }
        // After shutdown capture the final output only. The membership commit
        // below must see any edits made in other windows during these writes.
        if final { saveOutput(); return }
        let archives = owner.archived.values.map(owner.snapshotWorkspace)
        persistence.checkpoint(windows().map { $0.snapshot() }, archives: archives) { result in
            guard case .success = result else { completion(result); return }
            saveOutput()
        }
    }

    func closeWindow(_ window: WorkspaceWindow, review: @escaping WorkspacePersistence.Review,
                     completion: @escaping WriteCompletion) {
        guard persistence.canSave else { completion(.success(())); return }
        let all = windows()
        guard all.contains(where: { $0 === window }) else {
            completion(.failure(CocoaError(.fileWriteUnknown)))
            return
        }
        let histories = Set(window.state.workspaces.flatMap(\.terminalHistoryIDs))
        persistence.remove(from: all.filter { $0 !== window }.map { $0.snapshot() }, retiring: histories,
                           review: review, completion: afterLayoutChange(completion))
    }
}

extension WorkspaceWindow {
    fileprivate struct HistoryTarget {
        let terminal: TerminalView
        let id: UUID
    }

    fileprivate func historyTargets(includeActive: Bool) -> [HistoryTarget] {
        historyTargets(in: Array(archived.values) + (includeActive ? state.workspaces : []))
    }

    fileprivate func historyTargets(in workspaces: [WorkspaceState]) -> [HistoryTarget] {
        guard general.privacy.saveTerminalOutput else { return [] }
        var targets = [HistoryTarget]()
        for workspace in workspaces {
            for desk in workspace.desks {
                desk.layout.forEachPane { pane in
                    for tab in pane.tabs where tab.file == nil {
                        if let terminal = terminal(for: tab.id) {
                            targets.append(HistoryTarget(terminal: terminal, id: tab.historyID ?? tab.id))
                        }
                    }
                }
            }
        }
        return targets
    }

    func saveHistory(to store: WorkspaceStore, includeActive: Bool) throws {
        try saveHistory(to: store, targets: historyTargets(includeActive: includeActive))
    }

    private func saveHistory(to store: WorkspaceStore, targets: [HistoryTarget]) throws {
        var failure: Error?
        for target in targets {
            do {
                guard let output = try target.terminal.outputForCheckpoint() else { continue }
                try store.saveHistory(output, id: target.id)
            } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
}

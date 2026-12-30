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

    private func committed() {
        pendingSave?.cancel()
        pendingSave = nil
        saved()
    }

    private func snapshots(replacing next: WindowState) -> [WindowState] {
        windows().map { $0.state.id == next.id ? next : $0.snapshot() }
    }

    func saveLayout() throws {
        try persistence.save(windows().map { $0.snapshot() })
        committed()
    }

    func saveRemoval(_ next: WindowState, retiring histories: Set<UUID>) throws {
        let states = snapshots(replacing: next)
        guard states.contains(where: { $0.id == next.id }) else { throw CocoaError(.fileWriteUnknown) }
        // Retirement runs only after a successful write and excludes every
        // history referenced by the committed layout or an archive.
        persistence.discard(histories)
        try persistence.save(states)
        committed()
    }

    func archive(_ workspace: WorkspaceState, in owner: WorkspaceWindow,
                 before: WindowState, next: WindowState) throws {
        guard persistence.canSave else { throw CocoaError(.fileWriteNoPermission) }
        // A live archive survives a process crash only up to this checkpoint.
        // Failure must leave the workspace and its running terminals accessible.
        try owner.saveHistory(to: persistence.store, workspaces: [workspace])
        try persistence.archive(snapshots(replacing: before), replacing: next, workspace: workspace)
        committed()
    }

    func reopen(_ id: UUID, in next: WindowState) throws {
        let states = windows().isEmpty ? [next] : snapshots(replacing: next)
        try persistence.reopen(id, in: states)
        committed()
    }

    func delete(_ id: UUID) throws {
        try persistence.delete(id, keeping: windows().map { $0.snapshot() })
        committed()
    }

    typealias WriteCompletion = @MainActor (Result<Void, Error>) -> Void

    // AppKit is waiting for terminateLater. Capture UI state here, then let
    // the persistence queue finish the pre-interrupt layout before histories.
    func prepareForQuit(_ closing: [WorkspaceWindow], completion: @escaping WriteCompletion) {
        guard persistence.canSave else { completion(.success(())); return }
        let archives = closing.flatMap { $0.archived.values.map($0.snapshotWorkspace) }
        persistence.prepareForQuit(closing.map { $0.snapshot() }, archives: archives) { [self] result in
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
        var targets = closing.flatMap { $0.historyTargets(includeActive: true) }.makeIterator()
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
    func prepareWindowClose(_ owner: WorkspaceWindow) throws {
        guard persistence.canSave else { return }
        try saveLayout()
        try persistence.updateArchives(owner.archived.values.map(owner.snapshotWorkspace))
        try owner.saveHistory(to: persistence.store, includeActive: false)
    }

    func closeWindow(_ window: WorkspaceWindow) throws {
        guard persistence.canSave else { return }
        let all = windows()
        guard all.contains(where: { $0 === window }) else { throw CocoaError(.fileWriteUnknown) }
        try window.saveHistory(to: persistence.store, includeActive: false)
        for workspace in window.state.workspaces {
            persistence.discard(workspace.terminalHistoryIDs)
        }
        // Never remove the views until the new membership is committed.
        try persistence.save(all.filter { $0 !== window }.map { $0.snapshot() })
        committed()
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

    private func historyTargets(in workspaces: [WorkspaceState]) -> [HistoryTarget] {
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

    fileprivate func saveHistory(to store: WorkspaceStore, workspaces: [WorkspaceState]) throws {
        try saveHistory(to: store, targets: historyTargets(in: workspaces))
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

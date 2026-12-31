import Darwin
import Foundation
import os

// The PTY belongs to the main actor. Its completed VT export is a private
// temporary file which the writer can consume without touching the surface.
enum TerminalHistoryCapture: Sendable {
    case plain(String)
    case vt(URL)

    func consume() -> String? {
        switch self {
        case .plain(let text): return text
        case .vt(let file):
            guard file.isFileURL, file.lastPathComponent == "screen.txt" else { return nil }
            defer {
                unlink(file.path)
                rmdir(file.deletingLastPathComponent().path)
            }
            // Strip OSC palette and link metadata, retaining cell styles.
            return try? String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: #"\x1B\][^\x1B\x07]*(?:\x1B\\|\x07)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "\r", with: "")
                .trimmingCharacters(in: .newlines)
        }
    }
}

/// Serializes changes to the two existing snapshots under the application's
/// lifetime write lock. The active file determines membership after interruption.
@MainActor
final class WorkspacePersistence {
    private let writer = DispatchQueue(label: "dev.nomoo.workspace-writer", qos: .utility)
    private let disk: WorkspaceTransactions
    private var activeWrite: UUID?
    private(set) var committingLayout = false
    private var clearingOutput = false
    private var followUp: (() -> Void)?
    private var pendingRetirements = Set<UUID>()

    var store: WorkspaceStore { disk.store }
    var canSave: Bool { disk.canSave }
    var readOnlyReason: Error? { disk.readOnlyReason }
    var maintenanceError: Error? { disk.maintenanceError }
    var retired: Set<UUID> { writer.sync { disk.retired }.union(pendingRetirements) }

    init(store: WorkspaceStore) { disk = WorkspaceTransactions(store: store) }

    // Only startup can change lock ownership and read-only status.
    func open() throws -> [WindowState] { try disk.open() }

    func discard(_ ids: Set<UUID>) {
        if canSave { pendingRetirements.formUnion(ids) }
    }

    // Removing a desk can retire hundreds of tabs. Submit their IDs together
    // with the first snapshot taken after removal, never with an older one.
    private func takeRetirements() -> Set<UUID> {
        defer { pendingRetirements.removeAll() }
        return pendingRetirements
    }

    // A slow volume should never build up a queue of stale snapshots. Defer
    // capturing the next one until the last write has actually completed.
    func autosave(snapshot: @escaping () -> [WindowState]?,
                  completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        guard canSave else { completion(.failure(CocoaError(.fileWriteNoPermission))); return }
        guard activeWrite == nil, !committingLayout else {
            followUp = { [weak self] in self?.autosave(snapshot: snapshot, completion: completion) }
            return
        }
        guard let windows = snapshot() else { return }
        let token = UUID()
        activeWrite = token
        let candidates = takeRetirements()
        writer.async { [disk, weak self] in
            disk.discard(candidates)
            let result = Result { try disk.save(windows) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.activeWrite == token else { return }
                self.activeWrite = nil
                if let followUp = self.followUp {
                    self.followUp = nil
                    followUp()
                } else {
                    completion(result)
                }
            }
        }
    }

    // The current snapshot supersedes pending autosaves. Later edits may
    // enqueue another save, so never cancel a debounce from the callback.
    func checkpoint(_ windows: [WindowState], archives: [WorkspaceState] = [], deleting: UUID? = nil,
                    completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        guard canSave else { completion(.failure(CocoaError(.fileWriteNoPermission))); return }
        guard !committingLayout else { completion(.failure(CocoaError(.userCancelled))); return }
        activeWrite = nil
        followUp = nil
        let candidates = takeRetirements()
        writer.async { [disk] in
            let result = Result {
                disk.discard(candidates)
                try disk.save(windows)
                try disk.updateArchives(archives)
                if let deleting { try disk.checkDeletion(deleting, keeping: windows) }
            }
            FileIO.reply { completion(result) }
        }
    }

    func writeHistory(_ capture: TerminalHistoryCapture, id: UUID,
                      fallback: @escaping @MainActor @Sendable () -> String?,
                      completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        writer.async { [store, canSave] in
            // Consume even if writing is unavailable so the export is removed.
            let output = capture.consume()
            guard canSave else {
                FileIO.reply { completion(.failure(CocoaError(.fileWriteNoPermission))) }
                return
            }
            guard let output else {
                // Only a failed export read can reach this path. A failed
                // history write must still surface as a retryable error.
                FileIO.reply { [self] in
                    guard let text = fallback() else {
                        completion(.failure(CocoaError(.fileReadUnknown)))
                        return
                    }
                    writeHistory(.plain(text), id: id, fallback: fallback, completion: completion)
                }
                return
            }
            let result = Result { try store.saveHistory(output, id: id) }
            FileIO.reply { completion(result) }
        }
    }

    typealias Completion = @MainActor @Sendable (Result<Void, Error>) -> Void

    func clearSavedOutput(completion: @escaping Completion) {
        guard canSave else { return completion(.failure(CocoaError(.fileWriteNoPermission))) }
        guard !clearingOutput else { return completion(.failure(CocoaError(.fileWriteUnknown))) }
        clearingOutput = true
        writer.async { [self, store] in
            let result = Result { try store.clearSavedOutput() }
            FileIO.reply {
                self.clearingOutput = false
                completion(result)
            }
        }
    }

    func archive(_ before: [WindowState], replacing window: WindowState, workspace: WorkspaceState,
                 completion: @escaping Completion) {
        changeArchive({ try $0.archive(before, replacing: window, workspace: workspace) }, completion)
    }

    func reopen(_ id: UUID, in next: [WindowState], completion: @escaping Completion) {
        changeArchive({ try $0.reopen(id, in: next) }, completion)
    }

    func delete(_ id: UUID, keeping windows: [WindowState], completion: @escaping Completion) {
        changeArchive({ try $0.delete(id, keeping: windows) }, completion)
    }

    // The live windows still have the previous membership until completion.
    // Capture any deferred autosave only after applying the result on the main actor.
    private func changeArchive(_ change: @escaping @Sendable (WorkspaceTransactions) throws -> Void,
                               _ completion: @escaping Completion) {
        guard beginChange(completion) else { return }
        writer.async { [self, disk] in
            let result = Result { try change(disk) }
            FileIO.reply { [self] in finishChange(result, completion) }
        }
    }

    private func beginChange(_ completion: Completion) -> Bool {
        guard canSave else { completion(.failure(CocoaError(.fileWriteNoPermission))); return false }
        guard !committingLayout else { completion(.failure(CocoaError(.userCancelled))); return false }
        committingLayout = true
        activeWrite = nil
        followUp = nil
        let candidates = takeRetirements()
        if !candidates.isEmpty { writer.async { [disk] in disk.discard(candidates) } }
        return true
    }

    private func finishChange(_ result: Result<Void, Error>, _ completion: Completion) {
        completion(result)
        committingLayout = false
        let deferred = followUp
        followUp = nil
        deferred?()
    }

    typealias Review = @MainActor (@escaping (Bool) -> Void) -> Void

    // Keep the old layout authoritative until the final editor acknowledgement.
    // Only the atomic rename runs between the last check and releasing the views.
    func remove(from windows: [WindowState], retiring ids: Set<UUID>,
                review: @escaping Review, completion: @escaping Completion) {
        guard beginChange(completion) else { return }
        writer.async { [self, disk] in
            let staged = Result { try disk.stageLayout(windows) }
            FileIO.reply { [self] in
                switch staged {
                case .failure(let error): finishChange(.failure(error), completion)
                case .success(let file):
                    review { [self] approved in
                        let result = Result {
                            guard approved else {
                                writer.async { file.cancel() }
                                throw CocoaError(.userCancelled)
                            }
                            try file.publish()
                            writer.async { [disk] in
                                disk.discard(ids)
                                disk.maintain(windows)
                            }
                        }
                        finishChange(result, completion)
                    }
                }
            }
        }
    }
}

// After open(), all mutations of archive recovery and history retirement
// state are confined to WorkspacePersistence.writer. No operation calls UI.
private final class WorkspaceTransactions: @unchecked Sendable {
    let store: WorkspaceStore
    private var lock: Int32?
    private var pendingReconciliation: Set<UUID>?
    private(set) var readOnlyReason: Error?
    // Reporting a completed save must not wait for unrelated queued disk I/O.
    private let cleanupIssue = OSAllocatedUnfairLock<Error?>(initialState: nil)
    private(set) var maintenanceError: Error? {
        get { cleanupIssue.withLock { $0 } }
        set { cleanupIssue.withLock { $0 = newValue } }
    }
    private(set) var retired = Set<UUID>()
    var canSave: Bool { lock != nil && readOnlyReason == nil }

    init(store: WorkspaceStore) { self.store = store }

    deinit {
        if let lock { close(lock) }
    }

    func open() throws -> [WindowState] {
        precondition(lock == nil && readOnlyReason == nil)
        do { lock = try store.acquireWriteLock() }
        catch { readOnlyReason = error }
        let windows: [WindowState]
        do { windows = try store.load() }
        catch {
            readOnlyReason = error
            throw error
        }
        if canSave { maintain(windows, reconcile: !windows.isEmpty) }
        // Block even direct terminal history writes before creating sessions.
        // Transient archive I/O failures still use the normal retry path.
        if maintenanceError is WorkspaceStore.ConflictingArchives {
            readOnlyReason = CocoaError(.fileReadCorruptFile)
        }
        return windows
    }

    func discard(_ ids: Set<UUID>) {
        if canSave { retired.formUnion(ids) }
    }

    /// Do not let a duplicate left by a failed cleanup outlive its active
    /// workspace. A later close could otherwise make that duplicate reappear.
    private func prepare() throws {
        guard canSave else { throw CocoaError(.fileWriteNoPermission) }
        if let expected = pendingReconciliation {
            let windows = try store.load()
            // load() legitimately returns [] on a fresh installation. During
            // recovery a missing or changed authority cannot resolve a duplicate.
            guard Set(windows.flatMap { $0.workspaces.map(\.id) }) == expected else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try store.reconcileArchives(with: windows)
            pendingReconciliation = nil
        }
    }

    /// A committed layout stays committed if cleanup fails. Keep candidates
    /// for the next checkpoint and report cleanup separately to the user.
    func maintain(_ windows: [WindowState], reconcile: Bool = false) {
        do {
            if reconcile {
                pendingReconciliation = Set(windows.flatMap { $0.workspaces.map(\.id) })
                try store.reconcileArchives(with: windows)
                pendingReconciliation = nil
            }
            try store.retire(retired, excluding: windows)
            retired.removeAll()
            maintenanceError = nil
        } catch { maintenanceError = error }
    }

    func stageLayout(_ windows: [WindowState]) throws -> WorkspaceStore.StagedWrite {
        try prepare()
        return try store.stageLayout(windows)
    }

    func save(_ windows: [WindowState]) throws {
        try prepare()
        try store.save(windows)
        maintain(windows)
    }

    func archive(_ before: [WindowState], replacing window: WindowState, workspace: WorkspaceState) throws {
        try prepare()
        guard let index = before.firstIndex(where: { $0.id == window.id }),
              before[index].workspaces.contains(where: { $0.id == workspace.id }),
              !window.workspaces.contains(where: { $0.id == workspace.id }) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var next = before
        next[index] = window
        let closed = try store.loadClosed()
        let updated = [workspace] + closed.filter { $0.id != workspace.id }
        try store.validate(next.flatMap(\.workspaces) + updated)

        // Flush even a just-created or recently edited workspace before adding
        // its archive. Either side of the final rename has a complete copy.
        try store.save(before)
        try store.saveClosed(updated)
        do { try store.save(next) }
        catch {
            maintain(before, reconcile: true)
            throw error
        }
        maintain(next)
    }

    func reopen(_ id: UUID, in next: [WindowState]) throws {
        try prepare()
        let closed = try store.loadClosed()
        let active = next.flatMap(\.workspaces)
        guard closed.contains(where: { $0.id == id }), active.contains(where: { $0.id == id }) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        try store.validate(active + closed.filter { $0.id != id })
        try store.save(next)
        maintain(next, reconcile: true)
    }

    // Exercise the actual atomic replacement before stopping an archived job.
    // Keep the entry intact until the user-approved removal has succeeded.
    func checkDeletion(_ id: UUID, keeping windows: [WindowState]) throws {
        let saved = try store.loadClosed()
        guard saved.contains(where: { $0.id == id }),
              !windows.contains(where: { $0.workspaces.contains { $0.id == id } }) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        try store.saveClosed(saved)
    }

    func delete(_ id: UUID, keeping windows: [WindowState]) throws {
        try prepare()
        let saved = try store.loadClosed()
        guard let removed = saved.first(where: { $0.id == id }),
              !windows.contains(where: { $0.workspaces.contains { $0.id == id } }) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        try store.save(windows)
        try store.saveClosed(saved.filter { $0.id != id })
        discard(removed.terminalHistoryIDs)
        maintain(windows)
    }

    func updateArchives(_ snapshots: [WorkspaceState]) throws {
        guard !snapshots.isEmpty else { return }
        try prepare()
        var saved = try store.loadClosed()
        for snapshot in snapshots {
            if let index = saved.firstIndex(where: { $0.id == snapshot.id }) {
                saved[index] = snapshot
            } else {
                saved.append(snapshot)
            }
        }
        try store.saveClosed(saved)
    }
}

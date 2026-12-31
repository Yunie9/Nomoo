import AppKit

extension NomooCore {
    func controlTarget(_ command: ControlRequest, kind: CoreKind, rows: [CoreObject]? = nil) throws -> (WorkspaceWindow,CoreObject) {
        let ref = command.target ?? "self"
        guard ref == "self" || kind.decode(ref) != nil else {
            throw Failure("INVALID_ARGUMENT","Use self or a complete \(kind.rawValue) ID.")
        }
        var query = CoreRequest("get")
        query.source = command.source
        query.session = command.session
        query.instance = command.instance
        let item = try resolve(ref, kind, for: query, in: rows ?? snapshot())
        return (try availableOwner(of: item), item)
    }

    func cycle(_ q:ControlRequest) throws -> [String:Any] {
        guard let kind = CoreKind(rawValue:String(q.action.prefix(while: { $0 != "." }))) else {
            throw Failure("INVALID_ARGUMENT","Expected object type.")
        }
        let rows = try snapshot()
        let (_,item) = try controlTarget(q,kind:kind,rows:rows)
        let items = rows.filter { row in
            row.type == kind && row.windowId == item.windowId && row.workspaceId == item.workspaceId && row.deskId == item.deskId
        }
        guard let index = items.firstIndex(where:{ $0.id == item.id }) else {
            throw Failure("BUSY","Window unavailable.")
        }
        let next = items[(index + (q.action.hasSuffix(".prev") ? -1 : 1) + items.count) % items.count]
        guard try focus(next, in: rows) else { throw Failure("CONFLICT","Cannot focus this object.") }
        return ["id":next.id,"type":kind.rawValue]
    }
}

@MainActor
final class LifecycleOperations {
    typealias Failure = NomooCore.Failure
    private enum State: String { case pending, completed, blocked, conflict, failed }
    private var operations = [(id: String, state: State, message: String?)]()
    private var previews = [(id:String,scope:RemovalScope,expires:TimeInterval)]()

    func preview(_ scope:RemovalScope) -> [String:Any] {
        let id = UUID().uuidString
        previews.append((id,scope,ProcessInfo.processInfo.systemUptime + 60))
        if previews.count > 64 { previews.removeFirst() }
        return scope.details.merging(["revision":id]) { _,new in new }
    }

    private func begin(_ q: ControlRequest, _ scope:RemovalScope) throws -> String {
        guard q.yes, let token = q.revision else {
            throw Failure("CONFIRMATION_REQUIRED","Preview with --dry-run, then confirm with --yes --if-revision REV.")
        }
        guard let index = previews.firstIndex(where:{ $0.id == token }),
              previews[index].scope == scope, previews[index].expires > ProcessInfo.processInfo.systemUptime else {
            throw Failure("CONFLICT","The preview expired or the affected tabs or jobs changed. Preview again.")
        }
        guard scope.dirty.isEmpty else { throw Failure("CONFLICT","Save modified files before closing.") }
        if operations.count >= 128 {
            guard let index = operations.firstIndex(where: { $0.state != .pending }) else { throw Failure("BUSY","Too many pending operations.") }
            operations.remove(at:index)
        }
        previews.remove(at:index)
        let id = "op_" + CoreKind.encode(UUID())
        operations.append((id, .pending, nil))
        return id
    }

    func remove(_ request: ControlRequest, scope: RemovalScope, target: UUID,
                workspace: WorkspaceState, owner: WorkspaceWindow?, checkpoints: WorkspaceCheckpoints,
                erase: @escaping (WorkspaceState, WorkspaceWindow?, @escaping WorkspaceCheckpoints.WriteCompletion) -> Void) throws -> [String: String] {
        let operation = try begin(request, scope)
        let archived = request.action == "workspace.delete"

        func finish(_ state: State, _ message: String? = nil) {
            guard let i = operations.firstIndex(where: { $0.id == operation }), operations[i].state == .pending else { return }
            operations[i] = (operation, state, message)
        }

        func current() -> WorkspaceState? {
            guard NSApp.modalWindow == nil, owner?.window.attachedSheet == nil else { return nil }
            if archived {
                if let owner { return owner.archived[workspace.id] }
                return workspace
            }
            return owner?.state.workspaces.first { $0.id == workspace.id }
        }

        func matches(_ item: WorkspaceState, stopping: Bool) -> Bool {
            guard let actual = try? RemovalScope(action: scope.action, id: target, item: item, window: owner)
            else { return false }
            return stopping ? scope == actual : scope.canFinish(actual)
        }

        // Waiting for editor messages or writing a checkpoint can outlive
        // the previewed job. Never interrupt a different foreground process.
        let needsCheckpoint = scope.hasRunningJobs(in: owner)
        let checkpoint: WorkspaceClosure.Checkpoint = { done in
            guard needsCheckpoint || archived else { done(.success(())); return }
            checkpoints.checkpointBeforeStop(deleting: archived ? workspace.id : nil) { result in
                if case .failure = result {
                    finish(.failed, "Could not save the current layout before stopping tasks.")
                }
                done(result)
            }
        }
        func beforeStop() -> Bool {
            guard needsCheckpoint || !scope.hasRunningJobs(in: owner),
                  let item = current(), matches(item, stopping: true) else {
                finish(.conflict, "The target or foreground job changed before shutdown.")
                return false
            }
            return true
        }

        func commit(_ stopped: Bool) {
            guard stopped else {
                finish(.blocked, "An editor or a running task prevented closing.")
                return
            }
            guard let item = current(), matches(item, stopping: false), !scope.hasRunningJobs(in: owner) else {
                finish(.conflict, "The target, its edits or its running tasks changed while closing.")
                return
            }
            if archived {
                erase(item, owner) { result in
                    switch result {
                    case .success: finish(.completed)
                    case .failure: finish(.failed, "Could not delete the workspace. The archive was kept.")
                    }
                }
                return
            }
            guard let owner else { finish(.conflict, "Window unavailable."); return }
            owner.commitRemoval(scope, checkpoints: checkpoints, validate: {
                guard let latest = current() else { return false }
                return matches(latest, stopping: false) && !scope.hasRunningJobs(in: owner)
            }) { saved in
                if saved { finish(.completed) }
                else { finish(.failed, "Could not commit the close. Check the open files and workspace storage.") }
            }
        }
        if let owner {
            owner.stopForRemoval(scope.tabs, interactive: false, checkpoint: checkpoint,
                                 beforeStop: beforeStop, completion: commit)
        } else {
            commit(true)
        }
        return try get(operation)
    }

    func get(_ id:String) throws -> [String:String] {
        guard let entry = operations.first(where:{ $0.id == id }) else {
            throw Failure("TARGET_GONE","Operation is unavailable or expired.")
        }
        var result = ["id": id, "operationId": id, "state": entry.state.rawValue]
        result["message"] = entry.message
        return result
    }
}

/// A preview is scoped to one exact target and set of sessions. Store no output or file contents.
struct RemovalScope: Equatable {
    let action: String
    let target: String
    let workspace: UUID
    let owner: UUID?
    let tabs: [UUID]
    let panes: [UUID]
    let desks: [UUID]
    let removeWorkspace: Bool
    let removeDesk: UUID?
    let dirty: [UUID]
    let sessions: [UUID?]
    let jobs: [String?]

    @MainActor init(action:String, id:UUID, item:WorkspaceState, window:WorkspaceWindow?) throws {
        self.action = action
        workspace = item.id
        owner = window?.state.id
        let whole = action.hasPrefix("workspace.")
        let isDesk = action == "desk.close", isPane = action == "pane.close"
        let kind: CoreKind = whole ? .workspace : isDesk ? .desk : isPane ? .pane : .tab
        target = kind.id(id)
        let selected = item.desks.filter { desk in
            if whole { return id == item.id }
            if isDesk { return desk.id == id }
            return desk.layout.panes.contains { pane in isPane ? pane.id == id : pane.tabs.contains { $0.id == id } }
        }
        let groups = selected.flatMap { $0.layout.panes }
        let affected = groups.flatMap { pane in
            pane.tabs.filter { tab in whole || isDesk || (isPane ? pane.id == id : tab.id == id) }
        }
        guard let first = selected.first, !affected.isEmpty else { throw NomooCore.Failure("TARGET_GONE","Target has already closed.") }
        let ids = affected.map(\.id)
        let members = Set(ids)
        tabs = ids
        desks = selected.map(\.id)
        panes = groups.filter { $0.tabs.allSatisfy { members.contains($0.id) } }.map(\.id)
        let entireDesk = !whole && first.layout.contents.count == ids.count
        removeDesk = entireDesk ? first.id : nil
        removeWorkspace = whole || (entireDesk && item.desks.count == 1)
        dirty = ids.filter { window?.hasUnsavedChanges($0) == true }
        sessions = ids.map { window?.terminal(for:$0)?.sessionID }
        jobs = ids.map { id -> String? in
            guard let view = window?.terminal(for:id), let pid = view.foregroundPID else { return nil }
            guard let job = TerminalJob.foreground(view,pid:pid) else { return String(pid) }
            return "\(job.pid):\(job.seconds).\(job.micros):\(job.name)"
        }
    }

    var details:[String:Any] {
        let archive = action == "workspace.close"
        return ["id":target, "action":action,"archive":archive,
                "workspaceId":CoreKind.workspace.id(workspace), "removesWorkspace":removeWorkspace && !archive,
                "deskIds":desks.map(CoreKind.desk.id),"removesDesk":removeDesk != nil || action == "workspace.delete",
                "paneIds":panes.map(CoreKind.pane.id),"tabIds":tabs.map(CoreKind.tab.id),
                "sessionIds":sessions.compactMap { $0.map(CoreKind.session.id) },
                "dirtyTabIds":dirty.map(CoreKind.tab.id),"foreground":jobs.compactMap { $0 }]
    }

    @MainActor func hasRunningJobs(in owner: WorkspaceWindow?) -> Bool {
        tabs.contains { tab in
            guard let view = owner?.terminal(for: tab), let pid = view.foregroundPID else { return false }
            return !TerminalJob.jobs(view, foreground: pid).isEmpty
        }
    }

    func canFinish(_ other: RemovalScope) -> Bool {
        // The foreground job should be gone after graceful shutdown. Revalidate every other effect.
        action == other.action && target == other.target && workspace == other.workspace && owner == other.owner
            && tabs == other.tabs && panes == other.panes && desks == other.desks && sessions == other.sessions
            && removeWorkspace == other.removeWorkspace && removeDesk == other.removeDesk && other.dirty.isEmpty
    }
}

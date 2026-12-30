import AppKit
import Darwin
import Foundation

@main @MainActor
private enum WorkspaceStoreSmoke {
    private enum Failure: Error { case unexpected(String) }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure.unexpected(message) }
    }

    private static func expectFailure(_ message: String, _ operation: () throws -> Void) throws {
        do { try operation() }
        catch { return }
        throw Failure.unexpected(message)
    }

    private static func waitForSave(_ done: () -> Bool) throws {
        let timeout = Date().addingTimeInterval(5)
        while !done(), Date() < timeout {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        try check(done(), "missing background save completion")
    }

    private static func autosaves(in root: URL) throws {
        let store = WorkspaceStore(url: root.appendingPathComponent("autosave.json"))
        let persistence = WorkspacePersistence(store: store)
        _ = try persistence.open()
        let readOnly = WorkspacePersistence(store: store)
        _ = try readOnly.open()
        var result: Result<Void, Error>?
        readOnly.autosave(snapshot: { [] }) { result = $0 }
        try waitForSave { result != nil }
        try expectFailure("read-only autosave succeeded") { try result?.get() }

        let state = WindowState(workspace: WorkspaceState(directory: root))
        let retired = UUID()
        try store.saveHistory("retire me", id: retired)
        var captures = [Int]()
        var completions = [Int]()
        result = nil
        // The main queue cannot deliver the first completion until this burst ends.
        for version in 0..<40 {
            if version == 1 { persistence.discard([retired]) }
            persistence.autosave(snapshot: {
                captures.append(version)
                var latest = state
                latest.workspaces[0].name = "version-\(version)"
                return [latest]
            }) {
                completions.append(version)
                result = $0
            }
        }
        try check(captures == [0], "busy writer retained redundant snapshots")
        try waitForSave { result != nil }
        try result?.get()
        try check(captures == [0, 39] && completions == [39], "intermediate layout was saved")
        try check(try store.load()[0].workspaces[0].name == "version-39", "newest change lost")
        try check(store.history(retired) == nil, "retirement lost during pending write")

        // A synchronous archive must win over both queued work and late callbacks.
        var stale = false
        persistence.autosave(snapshot: { [state] }) { _ in stale = true }
        persistence.autosave(snapshot: { stale = true; return [] }) { _ in stale = true }
        var next = state
        let removed = next.removeWorkspace(at: 0)
        try persistence.archive([state], replacing: next, workspace: removed)
        // Drain earlier callbacks by submitting a later, deliberately invalid layout.
        result = nil
        persistence.autosave(snapshot: { [next, next] }) { result = $0 }
        try waitForSave { result != nil }
        try expectFailure("invalid autosave succeeded") { try result?.get() }
        try check(!stale, "archive did not invalidate previous automatic writes")
        try check(try store.load()[0].selectedWorkspace == next.selectedWorkspace, "archive overwritten")
        try check(try store.loadClosed().map(\.id) == [removed.id], "archived workspace lost")
    }

    private static func interruptedCleanup(in root: URL) throws {
        let store = WorkspaceStore(url: root.appendingPathComponent("recovery.json"))
        let active = WindowState(workspace: WorkspaceState(directory: root))
        let archive = store.url.appendingPathExtension("closed")
        let damaged = Data("[".utf8)
        try store.save([active])
        try damaged.write(to: archive)
        let persistence = WorkspacePersistence(store: store)
        _ = try persistence.open()
        try check(persistence.maintenanceError != nil, "missing archive recovery warning")
        try expectFailure("saved over unresolved archive") { try persistence.save([]) }
        try check(try Data(contentsOf: archive) == damaged, "damaged archive overwritten")

        // A missing layout is valid on first run, but not between recovery attempts.
        try store.saveClosed(active.workspaces)
        try FileManager.default.removeItem(at: store.url)
        try expectFailure("lost active authority during reconciliation") { try persistence.save([]) }
        try check(try store.loadClosed().first?.id == active.selectedWorkspace, "last copy removed")
        try store.save([active])
        try persistence.save([])
        try check(try store.loadClosed().isEmpty && store.load().isEmpty, "old archive resurrected")
        try check(persistence.maintenanceError == nil, "cleanup never recovered")

        try FileManager.default.removeItem(at: archive)
        try FileManager.default.createSymbolicLink(at: archive, withDestinationURL: root.appendingPathComponent("missing"))
        try expectFailure("dangling archive treated as empty") { _ = try store.loadClosed() }
        try expectFailure("dangling archive overwritten") { try store.saveClosed([]) }
    }

    private static func quitWrites(in root: URL) throws {
        let store = WorkspaceStore(url: root.appendingPathComponent("quit.json"))
        let persistence = WorkspacePersistence(store: store)
        _ = try persistence.open()
        var state = WindowState(workspace: WorkspaceState(directory: root))
        let archive = WorkspaceState(directory: root)
        var stale = false
        persistence.autosave(snapshot: { [state] }) { _ in stale = true }
        persistence.autosave(snapshot: { stale = true; return [] }) { _ in stale = true }
        state.workspaces[0].name = "quit snapshot"
        var saved: Result<Void, Error>?
        let id = state.workspaces[0].desks[0].focus
        persistence.prepareForQuit([state], archives: [archive]) { result in
            if case .failure = result { saved = result; return }
            persistence.writeHistory(.plain("last line"), id: id, fallback: { nil }) { saved = $0 }
        }
        try check(saved == nil, "quit completed inline")
        // AppKit may not service the main dispatch queue during terminateLater.
        let deadline = Date().addingTimeInterval(5)
        while saved == nil, Date() < deadline {
            RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.02))
        }
        try check(saved != nil, "missing quit callback in modal mode")
        try saved?.get()
        try check(!stale && store.history(id) == "last line", "quit history not committed")
        try check(try store.loadClosed().map(\.id) == [archive.id], "archived layout missing at quit")
        try check(try store.load().first?.workspaces.first?.name == "quit snapshot", "quit lost to autosave")

        let directory = root.appendingPathComponent("vt-export")
        let screen = directory.appendingPathComponent("screen.txt")
        let color = "\u{1B}[32mgreen\u{1B}[0m"
        for readable in [true, false] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let vt = "\u{1B}]2;title\u{7}\r\n\(color)\r\n"
            try (readable ? Data(vt.utf8) : Data([0xFF])).write(to: screen)
            var fallbacks = 0
            saved = nil
            persistence.writeHistory(.vt(screen), id: id, fallback: {
                MainActor.preconditionIsolated()
                fallbacks += 1
                return "plain fallback"
            }) { saved = $0 }
            try waitForSave { saved != nil }
            try saved?.get()
            try check(fallbacks == (readable ? 0 : 1), "unexpected VT fallback count")
            try check(store.history(id) == (readable ? color : "plain fallback"), "invalid VT output")
            try check(!FileManager.default.fileExists(atPath: directory.path), "leaked VT export")
        }
    }

    private static func interruptedWrites(in root: URL) throws {
        let store = WorkspaceStore(url: root.appendingPathComponent("write.json"))
        let active = WindowState(workspace: WorkspaceState(directory: root))
        let id = active.workspaces[0].desks[0].focus
        let file = store.historyFile(id)
        let fm = FileManager.default
        try check(try store.restorableHistoryFile(id) == nil, "missing history treated as readable")
        try store.save([active])
        try store.saveClosed(active.workspaces)
        let archive = store.url.appendingPathExtension("closed")
        for file in [store.url, archive] {
            var info = stat()
            try check(lstat(file.path, &info) == 0 && info.st_mode & 0o777 == 0o600,
                      "layout published without private permissions")
        }
        try store.saveHistory("original", id: id)

        // Interrupt the actual writes after 128 bytes. Only this smoke process
        // is affected. Restore its soft limit before testing a normal retry.
        do {
            var limit = rlimit()
            try check(getrlimit(RLIMIT_FSIZE, &limit) == 0, "getrlimit")
            var small = rlimit(rlim_cur: 128, rlim_max: limit.rlim_max)
            let previous = signal(SIGXFSZ, SIG_IGN)
            defer {
                precondition(setrlimit(RLIMIT_FSIZE, &limit) == 0)
                signal(SIGXFSZ, previous)
            }
            try check(setrlimit(RLIMIT_FSIZE, &small) == 0, "setrlimit")
            try expectFailure("accepted partial output") { try store.saveHistory(String(repeating: "测", count: 256), id: id) }
            try expectFailure("accepted partial layout") { try store.save([active.startingNewSessions()]) }
            try expectFailure("accepted partial archive") { try store.saveClosed(active.startingNewSessions().workspaces) }
        }
        try check(try store.load().first?.workspaces[0].desks[0].focus == id, "previous layout damaged")
        try check(try store.loadClosed().first?.desks[0].focus == id, "previous archive damaged")
        try check(store.history(id) == "original", "previous output damaged")
        try check(try fm.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == [id.uuidString],
                  "incomplete output file left behind")
        try store.saveHistory("retry", id: id)
        try check(store.history(id) == "retry", "failed write did not recover")

        let linked = UUID()
        let link = store.historyFile(linked)
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        try expectFailure("replayed redirected output") { _ = try store.restorableHistoryFile(linked) }
        try expectFailure("overwrote redirected output") { try store.saveHistory("unexpected", id: linked) }
        try check(try fm.destinationOfSymbolicLink(atPath: link.path) == file.path, "output link replaced")
        try check(store.history(id) == "retry", "another session's output changed")
        let duplicate = store.historyFile(UUID())
        try fm.linkItem(at: file, to: duplicate)
        try expectFailure("overwrote hard-linked output") { try store.saveHistory("unexpected", id: id) }
        try check(try String(contentsOf: duplicate, encoding: .utf8) == "retry", "linked output damaged")
    }

    private static func conflictingArchives(in root: URL) throws {
        let store = WorkspaceStore(url: root.appendingPathComponent("collision.json"))
        let live = WindowState(workspace: WorkspaceState(directory: root))
        var archived = WorkspaceState(directory: root)
        let history = live.workspaces[0].desks[0].focus
        archived.desks[0].layout = archived.desks[0].layout.mappingTabs { tab in
            var copy = tab
            copy.historyID = history
            return copy
        }
        try store.save([live])
        try store.saveClosed([archived])
        let persistence = WorkspacePersistence(store: store)
        try check(try persistence.open().first?.id == live.id, "active layout not retained")
        try check(!persistence.canSave && persistence.readOnlyReason != nil, "shared histories writable")
        try expectFailure("conflicting layout replaced") { try persistence.save([]) }
        try check(try store.loadClosed().first?.id == archived.id, "conflicting archive lost")
    }

    private static func invalidLocations(in root: URL) throws {
        let store = WorkspaceStore(url: root.appendingPathComponent("store.json"))
        var remote = URLComponents(url: root, resolvingAgainstBaseURL: true)!
        remote.host = "remote.example"
        try check(!WorkspaceState.usableDirectory(remote.url!), "remote directory became local")
        var item = WorkspaceState(directory: root)
        item.rootDirectory = remote.url
        try expectFailure("remote root saved") { try store.saveClosed([item]) }
        item.rootDirectory = nil
        item.desks[0].layout = item.desks[0].layout.mappingTabs { tab in
            var copy = tab
            copy.file = remote.url?.appendingPathComponent("readme.txt")
            return copy
        }
        try expectFailure("remote tab restored") { try store.validate([item]) }
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("nomoo-store-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try invalidLocations(in: root)
        try interruptedWrites(in: root)
        try conflictingArchives(in: root)
        try interruptedCleanup(in: root)
        print("PASS interrupted writes, retries, redirected records and duplicate recovery")
        try autosaves(in: root)
        try quitWrites(in: root)
        let store = WorkspaceStore(url: root.appendingPathComponent("state.json"))

        // Seed both kinds of history without invoking zsh or touching a user's home directory.
        func seed(_ id: UUID) throws -> URL {
            try store.saveHistory("output \(id)", id: id)
            let directory = try store.prepareZsh(id)
            let file = directory.appendingPathComponent(".zsh_history.\(id.uuidString)")
            try "echo \(id)".write(to: file, atomically: true, encoding: .utf8)
            return file
        }
        func retained(_ id: UUID, _ file: URL) throws {
            try check(store.history(id) == "output \(id)", "terminal output lost")
            try check(try String(contentsOf: file, encoding: .utf8) == "echo \(id)", "command history lost")
        }
        func removed(_ id: UUID, _ file: URL) throws {
            try check(!fm.fileExists(atPath: store.historyFile(id).path), "terminal output left behind")
            try check(!fm.fileExists(atPath: file.deletingLastPathComponent().path), "command directory left behind")
        }

        let active = WorkspaceState(directory: root, name: "Active")
        let archived = WorkspaceState(directory: root, name: "Archived")
        let activeID = active.desks[0].focus
        let archivedID = archived.desks[0].focus
        let retiredID = UUID(), unrelatedID = UUID()
        let activeFile = try seed(activeID), archivedFile = try seed(archivedID)
        let retiredFile = try seed(retiredID), unrelatedFile = try seed(unrelatedID)
        let candidates: Set<UUID> = [activeID, archivedID, retiredID]
        try store.save([WindowState(workspace: active)])

        // Interrupt an archive transition after writing the same workspace to both files.
        var stale = active
        stale.name = "Stale"
        try store.saveClosed([stale, archived])
        let persistence = WorkspacePersistence(store: store)
        let loaded = try persistence.open()
        try check(persistence.canSave, "first instance is read-only")
        let second = WorkspacePersistence(store: store)
        _ = try second.open()
        try check(!second.canSave, "second instance owns the write lock")
        try expectFailure("read-only write succeeded") { try second.save([]) }
        try expectFailure("read-only deletion succeeded") { try second.delete(archived.id, keeping: loaded) }

        func save(_ windows: [WindowState]) throws {
            persistence.discard(candidates)
            try persistence.save(windows)
        }
        try check(try store.loadClosed().map(\.id) == [archived.id], "overlapping archive survived")
        try check(loaded.first?.workspaces.first?.name == active.name, "active workspace replaced")

        // Different windows can still collide at Desk, split or Pane level.
        var duplicate = WindowState(workspace: active).startingNewSessions()
        duplicate.workspaces[0].id = UUID()
        duplicate.selectedWorkspace = duplicate.workspaces[0].id
        try expectFailure("duplicate Desk saved") { try save(loaded + [duplicate]) }
        try check(try store.load().count == 1, "invalid save replaced the last good layout")
        try retained(retiredID, retiredFile)
        try expectFailure("duplicate archive saved") { try store.saveClosed([archived, archived]) }
        try check(try store.loadClosed().map(\.id) == [archived.id], "invalid save replaced the archive")
        // Simulate corrupt data from an earlier version without using the validated writer.
        try JSONEncoder().encode(loaded + [duplicate]).write(to: store.url)
        try expectFailure("duplicate Desk accepted") { _ = try store.load() }
        duplicate.workspaces[0].desks[0].id = UUID()
        duplicate.workspaces[0].selectedDesk = duplicate.workspaces[0].desks[0].id
        try JSONEncoder().encode(loaded + [duplicate]).write(to: store.url)
        try expectFailure("duplicate Pane accepted") { _ = try store.load() }
        try store.save(loaded)

        var windows = loaded
        for _ in 0..<2 {
            let previous = windows[0].workspaces[0].desks[0].focus
            windows = windows.map { $0.startingNewSessions() }
            let desk = windows[0].workspaces[0].desks[0]
            try check(desk.focus != previous && desk.layout.contents[0].id == desk.focus, "stale tab identity")
            try check(desk.layout.contents[0].historyID == activeID, "history identity changed")
            try save(windows)
            windows = try store.load()
            try retained(activeID, activeFile)
            try retained(archivedID, archivedFile)
            try removed(retiredID, retiredFile)
            try retained(unrelatedID, unrelatedFile)
        }

        let closedURL = store.url.appendingPathExtension("closed")
        try Data("[".utf8).write(to: closedURL)
        try expectFailure("corrupt archive silently replaced") { try store.reconcileArchives(with: windows) }
        try save([])
        try check(try store.load().isEmpty, "cleanup failure rolled back a committed layout")
        try check(persistence.maintenanceError != nil, "unreadable archive did not defer cleanup")
        try check(persistence.retired == candidates, "lost pending cleanup")
        try retained(activeID, activeFile)
        try retained(archivedID, archivedFile)
        try store.saveClosed([archived])

        // A non-empty directory makes an atomic layout write fail even with elevated permissions.
        try fm.removeItem(at: store.url)
        try fm.createDirectory(at: store.url, withIntermediateDirectories: false)
        try Data().write(to: store.url.appendingPathComponent("block"))
        try expectFailure("layout write should have failed") { try save([]) }
        try expectFailure("archive deleted without a valid layout") { try persistence.delete(archived.id, keeping: []) }
        try check(try store.loadClosed().map(\.id) == [archived.id], "failed deletion changed the archive")
        try retained(activeID, activeFile)
        try fm.removeItem(at: store.url)

        try persistence.save([])
        try check(persistence.maintenanceError == nil, "cleanup did not recover")
        try removed(activeID, activeFile)
        try retained(archivedID, archivedFile)
        // A workspace can share a history ID with its previous incarnation, never with another live tab.
        let restored = WindowState(workspace: archived).startingNewSessions()
        var collision = WindowState(workspace: WorkspaceState(directory: root))
        collision.workspaces[0].desks[0].layout = collision.workspaces[0].desks[0].layout.mappingTabs { tab in
            var result = tab
            result.historyID = archivedID
            return result
        }
        try expectFailure("overlapping history identity") {
            try persistence.reopen(archived.id, in: [collision, restored])
        }
        try check(try store.load().isEmpty, "history collision modified active layout")
        try persistence.reopen(archived.id, in: [restored])
        try check(try store.loadClosed().isEmpty, "reopened workspace still archived")
        // A new Tab may still be inside the 300 ms debounce window. Reject the
        // final active snapshot after the archive write and verify the fallback.
        var latest = restored
        let extra = ContentTab(directory: root)
        guard case .terminal(var pane) = latest.workspaces[0].desks[0].layout else {
            throw Failure.unexpected("fixture missing pane")
        }
        pane.tabs.append(extra)
        latest.workspaces[0].desks[0].layout = .terminal(pane)
        var next = latest
        let closing = next.removeWorkspace(at: 0)
        var invalid = next
        invalid.selectedWorkspace = UUID()
        try expectFailure("invalid final layout committed") {
            try persistence.archive([latest], replacing: invalid, workspace: closing)
        }
        try check(try store.loadClosed().isEmpty, "failed archive left a duplicate")
        let pending = try store.load()[0].workspaces[0].desks[0].layout.contents
        try check(pending.last?.id == extra.id, "interrupted archive lost a new tab")
        try persistence.archive([latest], replacing: next, workspace: closing)
        try check(try store.load().first?.selectedWorkspace == next.selectedWorkspace, "wrong replacement workspace")
        try retained(archivedID, archivedFile)
        try check(try store.loadClosed()[0].desks[0].layout.contents.last?.id == extra.id, "archived tab lost")
        try persistence.delete(archived.id, keeping: [next])
        try removed(archivedID, archivedFile)
        try retained(unrelatedID, unrelatedFile)
        // Clearing output is distinct from destroying a tab. Keep commands and non-snapshot entries.
        let folder = store.historyFile(unrelatedID).deletingLastPathComponent()
        let marker = folder.appendingPathComponent("keep.txt")
        let staged = folder.appendingPathComponent(".nomoo-output-\(UUID())")
        let unknown = folder.appendingPathComponent(".nomoo-output-keep")
        let stagedLink = folder.appendingPathComponent(".nomoo-output-\(UUID())")
        let directory = store.historyFile(UUID())
        let link = store.historyFile(UUID())
        try Data("keep".utf8).write(to: marker)
        try Data("partial".utf8).write(to: staged)
        try Data("keep".utf8).write(to: unknown)
        try fm.createSymbolicLink(at: stagedLink, withDestinationURL: marker)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: marker)
        try store.clearSavedOutput()
        try check(!fm.fileExists(atPath: staged.path), "unpublished output was not cleared")
        try check(fm.fileExists(atPath: unknown.path), "unrelated hidden file removed")
        try check(try fm.destinationOfSymbolicLink(atPath: stagedLink.path) == marker.path, "staged symlink changed")
        try check(!fm.fileExists(atPath: store.historyFile(unrelatedID).path), "saved output was not cleared")
        try check(try String(contentsOf: unrelatedFile, encoding: .utf8) == "echo \(unrelatedID)", "commands cleared")
        try check(try Data(contentsOf: marker) == Data("keep".utf8), "unrelated file changed")
        try check(fm.fileExists(atPath: directory.path), "unrelated directory removed")
        try check(try fm.destinationOfSymbolicLink(atPath: link.path) == marker.path, "symlink changed")
        print("PASS serial autosaves, workspace recovery, stable history IDs, reference-aware cleanup, failed saves and output clearing")
    }
}

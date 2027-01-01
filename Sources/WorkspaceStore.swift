import Darwin
import Foundation

struct WorkspaceStore {
    let url: URL
    private static let stagingPrefix = ".nomoo-output-"

    // Distinguish an absent record from a dangling link or an unreadable
    // entry. Neither restoration nor cleanup may follow a redirected path.
    private func exists(_ path: URL, directory: Bool = false) throws -> Bool {
        var info = stat()
        guard lstat(path.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let kind = info.st_mode & S_IFMT
        guard directory ? kind == S_IFDIR : (kind == S_IFREG && info.st_nlink == 1) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return true
    }

    func historyFile(_ id: UUID) -> URL {
        url.appendingPathExtension("history").appendingPathComponent(id.uuidString)
    }

    func restorableHistoryFile(_ id: UUID) throws -> URL? {
        let file = historyFile(id)
        guard try exists(file.deletingLastPathComponent(), directory: true), try exists(file) else { return nil }
        guard access(file.path, R_OK) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return file
    }

    func history(_ id: UUID) -> String? {
        guard let file = try? restorableHistoryFile(id) else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    private func commandDirectory(_ id: UUID) -> URL {
        url.appendingPathExtension("commands").appendingPathComponent(id.uuidString, isDirectory: true)
    }

    // Let zsh load the original startup files and history before switching at the first prompt.
    func prepareZsh(_ id: UUID) throws -> URL {
        let directory = commandDirectory(id)
        _ = try exists(directory.deletingLastPathComponent(), directory: true)
        _ = try exists(directory, directory: true)
        _ = try exists(directory.appendingPathComponent(".zsh_history.\(id.uuidString)"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let bootstrap = #"""
        typeset -g _nomoo_history_file="$ZDOTDIR/.zsh_history.${ZDOTDIR:t}"
        if (( ${+NOMOO_ORIGINAL_ZDOTDIR} )); then
          export ZDOTDIR="$NOMOO_ORIGINAL_ZDOTDIR"
          unset NOMOO_ORIGINAL_ZDOTDIR
        else
          unset ZDOTDIR
        fi
        if [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]]; then
          builtin source "${ZDOTDIR:-$HOME}/.zshenv"
        fi
        if [[ -o interactive ]]; then
          # Install before .zshrc so prompt plugins can wrap the widget.
          # Ghostty ED 22 moves visible rows into scrollback before ZLE redraws.
          # Leave custom widgets and key bindings alone.
          if [[ $widgets[clear-screen] == builtin ]]; then
            function _nomoo_clear_screen() {
              builtin print -rn -- $'\e[22J'
              builtin zle .clear-screen
            }
            builtin zle -N clear-screen _nomoo_clear_screen
          fi
          function _nomoo_start_history() {
            precmd_functions=(${precmd_functions:#_nomoo_start_history})
            local destination="$_nomoo_history_file"
            unset _nomoo_history_file
            unfunction _nomoo_start_history
            [[ -n $HISTFILE && $SAVEHIST -gt 0 && $HISTSIZE -gt 0 ]] || return 0
            unsetopt SHARE_HISTORY INC_APPEND_HISTORY_TIME
            setopt INC_APPEND_HISTORY
            typeset -g +x HISTFILE="$destination"
            if [[ -s $HISTFILE ]]; then
              builtin fc -R "$HISTFILE"
            fi
          }
          precmd_functions+=(_nomoo_start_history)
        fi
        """#
        try Data(bootstrap.utf8).write(to: directory.appendingPathComponent(".zshenv"), options: .atomic)
        return directory
    }

    // Only the settings confirmation calls this. Leave live scrollback, zsh
    // history, and unrelated directory entries untouched.
    func clearSavedOutput() throws {
        let directory = url.appendingPathExtension("history")
        let manager = FileManager.default
        guard try exists(directory, directory: true) else { return }
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files {
            // A killed writer may leave its unpublished, private staging file.
            let name = file.lastPathComponent
            let id = name.hasPrefix(Self.stagingPrefix) ? String(name.dropFirst(Self.stagingPrefix.count)) : name
            guard UUID(uuidString: id) != nil else { continue }
            let attrs = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { continue }
            try manager.removeItem(at: file)
        }
    }

    private func forgetHistory(_ id: UUID) throws {
        let commands = commandDirectory(id)
        for path in [commands, historyFile(id)] {
            guard try exists(path.deletingLastPathComponent(), directory: true),
                  try exists(path, directory: path == commands) else { continue }
            do { try FileManager.default.removeItem(at: path) }
            catch CocoaError.fileNoSuchFile { continue }
        }
    }

    // A freshly started shell draws its own prompt. Only omit a bare trailing
    // prompt if the same prefix also introduced a command on an earlier line.
    private static func withoutRepeatedPrompt(_ text: String) -> String {
        guard let newline = text.lastIndex(of: "\n") else { return text }
        let prompt = text[text.index(after: newline)...]
        guard !prompt.isEmpty, prompt.utf8.count <= 256,
              ["% ", "$ ", "# ", "❯ ", "➜ "].contains(where: { prompt.hasSuffix($0) }) else { return text }
        let preceding = text[..<newline]
        guard preceding.split(separator: "\n").contains(where: {
            $0.hasPrefix(prompt) && $0.count > prompt.count
        }) else { return text }
        return String(preceding)
    }

    // The surface already includes the previous scrollback. Replace it once per checkpoint.
    func saveHistory(_ text: String, id: UUID) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = try restorableHistoryFile(id)
        let file = historyFile(id)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let limit = 1024 * 1024
        var tail = Data(Self.withoutRepeatedPrompt(text).utf8.suffix(limit))[...]
        while let first = tail.first, first & 0xc0 == 0x80 { tail = tail.dropFirst() }
        try publish(tail, to: file, prefix: Self.stagingPrefix)
    }

    // Layouts also contain private paths, titles and metadata. Publish the
    // permissions together with the bytes, including when replacing older 0644 files.
    private func publish(_ bytes: Data, to file: URL, prefix: String) throws {
        try stage(bytes, to: file, prefix: prefix).publish()
    }

    struct StagedWrite: Sendable {
        private let temporary: URL
        private let destination: URL

        fileprivate init(_ temporary: URL, to destination: URL) {
            self.temporary = temporary
            self.destination = destination
        }

        func publish() throws {
            guard rename(temporary.path, destination.path) == 0 else {
                let error = errno
                cancel()
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
            }
        }

        func cancel() { unlink(temporary.path) }
    }

    private func stage(_ bytes: Data, to file: URL, prefix: String) throws -> StagedWrite {
        let temporary = file.deletingLastPathComponent().appendingPathComponent(prefix + UUID().uuidString)
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_CLOEXEC | O_WRONLY, mode_t(0o600))
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            try handle.close()
            return StagedWrite(temporary, to: file)
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    func acquireWriteLock() throws -> Int32 {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(url.path + ".lock", O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_RDWR, mode_t(0o600))
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            close(fd)
            throw error
        }
        return fd
    }

    func load() throws -> [WindowState] {
        let windows: [WindowState] = try read(url)
        try validate(windows)
        return windows
    }

    private func read<T: Decodable>(_ file: URL) throws -> [T] {
        guard try exists(file) else { return [] }
        return try JSONDecoder().decode([T].self, from: Data(contentsOf: file))
    }

    private func validate(_ windows: [WindowState]) throws {
        guard Set(windows.map(\.id)).count == windows.count,
              windows.allSatisfy({ window in
                  window.workspaces.contains { $0.id == window.selectedWorkspace }
              }) else { throw CocoaError(.fileReadCorruptFile) }
        try validate(windows.flatMap(\.workspaces))
    }

    // The CLI resolves IDs across windows. Check each kind across the entire
    // snapshot, before creating a terminal or replacing any saved layout.
    func validate(_ workspaces: [WorkspaceState]) throws {
        var desks = Set<UUID>(), splits = Set<UUID>(), panes = Set<UUID>(), tabs = Set<UUID>()
        var histories = Set<UUID>()
        let invalid = CocoaError(.fileReadCorruptFile)
        func validateLayout(_ layout: SplitLayout, focus: UUID) throws -> Bool {
            switch layout {
            case .terminal(let pane):
                guard panes.insert(pane.id).inserted, pane.tabs.contains(where: { $0.id == pane.selected }) else {
                    throw invalid
                }
                for tab in pane.tabs {
                    guard tabs.insert(tab.id).inserted, tab.directory.isLocalFileLocation, tab.file?.isLocalFileLocation != false,
                          tab.tool == nil || (tab.file == nil && tab.historyID == nil),
                          !tab.isTerminal || histories.insert(tab.historyID ?? tab.id).inserted else {
                        throw invalid
                    }
                }
                return pane.selected == focus
            case .pair(let id, _, let ratio, let first, let second):
                guard splits.insert(id).inserted, ratio > 0, ratio < 1 else { throw invalid }
                let left = try validateLayout(first, focus: focus)
                let right = try validateLayout(second, focus: focus)
                return left || right
            }
        }

        guard Set(workspaces.map(\.id)).count == workspaces.count else { throw invalid }
        for workspace in workspaces {
            guard workspace.rootDirectory?.isLocalFileLocation != false,
                  workspace.desks.contains(where: { $0.id == workspace.selectedDesk }) else { throw invalid }
            for desk in workspace.desks {
                guard desks.insert(desk.id).inserted, try validateLayout(desk.layout, focus: desk.focus) else {
                    throw invalid
                }
            }
        }
    }

    private var closedURL: URL { url.appendingPathExtension("closed") }

    func loadClosed() throws -> [WorkspaceState] {
        let saved: [WorkspaceState] = try read(closedURL)
        try validate(saved)
        return saved
    }

    func saveClosed(_ saved: [WorkspaceState]) throws {
        try validate(saved)
        try stageSnapshot(saved, to: closedURL).publish()
    }

    struct ConflictingArchives: Error {}

    // An interrupted archive/reopen can leave an ID in both files. The active
    // layout on disk is authoritative. Run only after a successful, locked load.
    func reconcileArchives(with windows: [WindowState]) throws {
        guard !windows.isEmpty else { return }
        let active = Set(windows.flatMap { $0.workspaces.map(\.id) })
        let saved = try loadClosed()
        let remaining = saved.filter { !active.contains($0.id) }
        // A duplicate Workspace is recoverable. Distinct workspaces sharing
        // terminal history or layout IDs cannot safely be restored together.
        if !remaining.isEmpty {
            do { try validate(windows.flatMap(\.workspaces) + remaining) }
            catch { throw ConflictingArchives() }
        }
        if remaining.count != saved.count { try saveClosed(remaining) }
    }

    func save(_ windows: [WindowState]) throws {
        try stageLayout(windows).publish()
    }

    func stageLayout(_ windows: [WindowState]) throws -> StagedWrite {
        try validate(windows)
        return try stageSnapshot(windows, to: url)
    }

    private func stageSnapshot<T: Encodable>(_ snapshot: [T], to file: URL) throws -> StagedWrite {
        _ = try exists(file)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try stage(JSONEncoder().encode(snapshot), to: file, prefix: ".nomoo-layout-")
    }

    func retire(_ candidates: Set<UUID>, excluding windows: [WindowState]) throws {
        // Never scan for "orphans". Only retire explicitly closed sessions,
        // after the new layout is durable and both sources of references are readable.
        guard !candidates.isEmpty else { return }
        var retired = candidates
        for workspace in windows.flatMap(\.workspaces) { retired.subtract(workspace.terminalHistoryIDs) }
        for workspace in try loadClosed() { retired.subtract(workspace.terminalHistoryIDs) }
        for id in retired { try forgetHistory(id) }
    }
}

import Foundation

/// Titles are derived from layout order and reported terminal state, never keyboard focus.
/// Keep only directory inputs and resolved strings, not references to tabs or terminals.
@MainActor
final class WorkspaceTitles {
    private struct Directories: Equatable, Sendable {
        var terminals = Set<String>()
        var files = Set<String>()
    }

    private final class Project {
        let directories: Directories
        var name: String?
        init(_ directories: Directories, previous: String?) {
            self.directories = directories
            name = previous
        }
    }

    private var projects: [UUID: Project] = [:]
    private(set) var deskNames: [UUID: String] = [:]
    var onResolution: (() -> Void)?

    /// A changed directory set replaces the ticket, even for A → B → A.
    /// Keep the previous project name until we have a result, including a definitive nil.
    private func resolve(_ id: UUID, _ directories: Directories) {
        guard projects[id]?.directories != directories else { return }
        let ticket = Project(directories, previous: projects[id]?.name)
        projects[id] = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak ticket] in
            guard ticket != nil else { return }
            DispatchQueue.global(qos: .utility).async { [weak self, weak ticket] in
                let result = WorkspaceRootResolver.inspect(fixed: nil, terminals: Array(directories.terminals),
                                                           files: Array(directories.files))
                let name = result.root.map { ($0 as NSString).lastPathComponent }
                DispatchQueue.main.async { [weak self, weak ticket] in
                    guard let self, let ticket, ticket.name != name else { return }
                    ticket.name = name
                    self.onResolution?()
                }
            }
        }
    }

    /// Reserve manual names first. Continue from the last suffix for large groups
    /// of terminals that all start in the same directory.
    private struct Names {
        var used: Set<String>
        var next: [String: Int] = [:]

        mutating func claim(_ base: String) -> String {
            if used.insert(base).inserted { return base }
            var suffix = next[base] ?? 2
            while true {
                let candidate = base + " · \(suffix)"
                suffix += 1
                if used.insert(candidate).inserted {
                    next[base] = suffix
                    return candidate
                }
            }
        }
    }

    private struct DeskSummary {
        var manual: String?
        var agent: String?
        var terminalDirectory: String?
        var firstFile: ContentTab?

        func name(_ mode: GeneralPreferences.TitleMode) -> String? {
            guard mode != .fixed else { return nil }
            if mode == .automatic {
                if let task = manual ?? agent { return task }
                if terminalDirectory == nil { return firstFile?.label }
            }
            guard let path = terminalDirectory ?? firstFile?.file?.deletingLastPathComponent().path,
                  path != NSHomeDirectory(), path != "/" else { return nil }
            return (path as NSString).lastPathComponent
        }
    }

    func refresh(_ workspaces: inout [WorkspaceState], mode: GeneralPreferences.TitleMode,
                 terminal: (UUID) -> TerminalView?) {
        for i in workspaces.indices where workspaces[i].automaticName == nil {
            workspaces[i].migrateLegacyTitles(at: i)
        }
        var pending = Set(projects.keys)
        deskNames.removeAll(keepingCapacity: true)
        for workspace in workspaces {
            let infer = workspace.automaticName == true && workspace.rootDirectory == nil && mode != .fixed
            var directories = Directories()
            var names = Names(used: Set(workspace.desks.compactMap(\.title)))
            for (index, desk) in workspace.desks.enumerated() {
                var summary = DeskSummary()
                if infer || (desk.title == nil && mode != .fixed) {
                    desk.layout.forEachPane { pane in
                        for tab in pane.tabs {
                            if let file = tab.file {
                                if infer { directories.files.insert(file.deletingLastPathComponent().path) }
                                if summary.firstFile == nil { summary.firstFile = tab }
                            } else if tab.isTerminal {
                                let view = terminal(tab.id)
                                let path = view?.reportedDirectory ?? tab.directory.path
                                if infer { directories.terminals.insert(path) }
                                if summary.terminalDirectory == nil { summary.terminalDirectory = path }
                                if summary.manual == nil { summary.manual = tab.title }
                                if summary.agent == nil, let name = view?.compactProgramTitle,
                                   name == "Codex" || name == "OpenCode" { summary.agent = name }
                            }
                        }
                    }
                }
                if desk.title == nil {
                    deskNames[desk.id] = names.claim(summary.name(mode) ?? localized("Desk") + " \(index + 1)")
                }
            }
            if infer {
                pending.remove(workspace.id)
                resolve(workspace.id, directories)
            }
        }
        for id in pending { projects[id] = nil }
        applyNames(to: &workspaces)
    }

    func applyNames(to workspaces: inout [WorkspaceState]) {
        var names = Names(used: Set(workspaces.compactMap(\.manualTitle)))
        for i in workspaces.indices where workspaces[i].automaticName == true {
            let workspace = workspaces[i]
            let base = workspace.rootDirectory?.lastPathComponent ?? projects[workspace.id]?.name
                ?? localized("Workspace") + " \(i + 1)"
            let name = names.claim(base)
            if workspace.name != name { workspaces[i].name = name }
        }
    }
}

import Foundation

/// Format recognized OSC titles only. No process polling or path lookups.
struct TerminalTitle {
    static let local: TerminalTitle = {
        // The shell prints the local hostname. Do not resolve a network name on the UI thread.
        var name = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        let host = gethostname(&name, name.count - 1) == 0 ? String(cString: name) : ""
        return TerminalTitle(user: NSUserName(), host: host,
                             shell: getenv("SHELL").map { String(cString: $0) } ?? "")
    }()
    let user: String
    let host: String
    let shell: String

    private static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "tcsh", "ksh", "nu"]
    private static let agents = ["codex": "Codex", "opencode": "OpenCode"]

    func compact(_ title: String, folder: String) -> String? {
        guard !title.isEmpty else { return nil }
        let input = title[...]
        func label(_ name: String, _ directory: String) -> String {
            if directory.isEmpty { return name }
            if name.isEmpty { return directory }
            return name + " · " + directory
        }
        func pathName(_ path: Substring) -> String? {
            guard path == "~" || path.hasPrefix("~/") || path.hasPrefix("/"),
                  !path.hasPrefix("//"), !path.contains("://") else { return nil }
            return path.split(separator: "/").last.map(String.init) ?? "/"
        }
        func program(_ token: Substring, in directory: String) -> String? {
            guard !token.contains(where: \.isWhitespace),
                  !token.contains("/") || token.hasPrefix("/") || token.hasPrefix("~/") else { return nil }
            guard let executable = token.split(separator: "/").last,
                  !token.contains("/") || token.hasSuffix("/bin/" + executable) else { return nil }
            let name = executable.lowercased()
            return Self.shells.contains(name) ? label(name, directory) : Self.agents[name]
        }

        if let result = program(input, in: folder) { return result }
        guard input.contains("/") || input.contains("~") else { return title }
        // Common shell and program titles put the working directory on
        // either side of a separator. Keep descriptive task names intact.
        for separator in [" — ", " - ", " · ", ": ", " "] {
            guard let range = input.range(of: separator) else { continue }
            let left = input[..<range.lowerBound], right = input[range.upperBound...]
            if let directory = pathName(right), let result = program(left, in: directory) { return result }
            if let directory = pathName(left), let result = program(right, in: directory) { return result }
        }

        // Do not mistake executable argv or launch flags for a path.
        if let space = input.firstIndex(of: " "), input[..<space].contains("/bin/") { return title }
        let localShell = shell.split(separator: "/").last.map(String.init) ?? ""
        if let directory = pathName(input) { return label(localShell, directory) }
        guard let colon = input.firstIndex(of: ":"),
              let directory = pathName(input[input.index(after: colon)...].drop(while: \.isWhitespace)) else { return title }
        let identity = input[..<colon]
        let parts = identity.split(separator: "@")
        guard parts.count == 2, !identity.contains(where: \.isWhitespace), !identity.contains("/") else { return title }
        let machine = parts[1].lowercased()
        let isLocal = parts[0] == user && (machine == host.lowercased() || machine + ".local" == host.lowercased())
        return label(isLocal ? localShell : String(identity), directory)
    }
}

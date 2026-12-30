import Foundation

@main
enum TerminalTitleSmoke {
    static func main() {
        let format = TerminalTitle(user: "alex", host: "dev-mac.local", shell: "/bin/zsh")
        let cases: [(String, String?)] = [
            ("", nil),
            ("alex@dev-mac:~/Projects/nomoo", "zsh · nomoo"),
            ("alex@dev-mac.local: /Users/alex/My Project/", "zsh · My Project"),
            ("root@dev-mac:/tmp", "root@dev-mac · tmp"),
            ("dev@build:/var/app", "dev@build · app"),
            ("dev@build:/usr/bin/zsh", "dev@build · zsh"),
            ("~/Projects/代码", "zsh · 代码"),
            ("/", "zsh · /"),
            ("zsh", "zsh · repo"),
            ("fish ~/Projects/nomoo", "fish · nomoo"),
            ("/Users/alex/Work — bash", "bash · Work"),
            ("/opt/homebrew/bin/codex", "Codex"),
            ("/opt/homebrew/bin/OpenCode", "OpenCode"),
            ("OpenCode — ~/Projects/nomoo", "OpenCode"),
            ("codex - /tmp", "Codex"),
            ("Codex — review status changes", "Codex — review status changes"),
            ("zsh: command not found", "zsh: command not found"),
            ("/usr/bin/vim /tmp/note.md", "/usr/bin/vim /tmp/note.md"),
            ("Inspect /bin/bash", "Inspect /bin/bash"),
            ("https://example.com/user@host:/src", "https://example.com/user@host:/src"),
            ("Build 2/6 · 进行中", "Build 2/6 · 进行中")
        ]
        for (title, expected) in cases {
            let result = format.compact(title, folder: "repo")
            precondition(result == expected, "\(title) → \(String(describing: result))")
        }
        print("PASS compact local and remote titles, shell names, agent paths and custom program titles")
    }
}

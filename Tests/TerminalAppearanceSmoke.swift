import Darwin
import Foundation
import GhosttyKit

@main
struct TerminalAppearanceSmoke {
    static func main() throws {
        precondition(CommandLine.arguments.count == 2, "Pass the bundled Ghostty config path.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nomoo-appearance-test-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("ghostty.conf")
        let destination = root.appendingPathComponent("nomoo").appendingPathComponent(TerminalAppearance.filename)
        let sourceText = """
        # Only appearance keys are copied.
        font-family = "SF Mono"
        font-size = 17
        background = "#A1B2C3"
        palette = "2=102030"
        foreground = invalid
        font-size = inf
        command = /usr/bin/false
        config-file = /tmp/nomoo-untrusted.conf
        theme = some-other-file
        clipboard-read = allow
        scrollback-limit = 0
        """
        try Data(sourceText.utf8).write(to: source)
        try TerminalAppearance.store(from: source, at: destination)
        let imported = try String(contentsOf: destination, encoding: .utf8)
        precondition(imported == "font-family = \"SF Mono\"\nfont-size = 17.0\npalette = 2=#102030\n")

        // A later edit to the saved file must also pass through the allowlist.
        try Data((imported + "clipboard-read = allow\nconfig-file = /dev/null\n").utf8).write(to: destination)
        precondition(ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == 0)
        let base = URL(fileURLWithPath: CommandLine.arguments[1]).path
        TerminalAppearance.withOverlay(at: destination) { overlayPath in
            guard let overlayPath, let config = ghostty_config_new(),
                  let overlay = try? String(contentsOfFile: overlayPath, encoding: .utf8) else {
                preconditionFailure("No appearance overlay loaded")
            }
            defer { ghostty_config_free(config) }
            precondition(overlay == "font-family = \"\"\n" + imported)
            ghostty_config_load_file(config, base)
            ghostty_config_load_file(config, overlayPath)
            ghostty_config_finalize(config)
            var size: Float = 0
            var opacity: Float = 1
            var palette = ghostty_config_palette_s()
            var clipboardPolicy: UnsafePointer<CChar>?
            precondition(ghostty_config_get(config, &size, "font-size", 9) && size == 17)
            precondition(ghostty_config_get(config, &opacity, "background-opacity", 18) && opacity == 0)
            precondition(ghostty_config_get(config, &palette, "palette", 7))
            withUnsafeBytes(of: palette.colors) { precondition(Array($0[6..<9]) == [16, 32, 48]) }
            precondition(ghostty_config_get(config, &clipboardPolicy, "clipboard-read", 14))
            precondition(clipboardPolicy.map { String(cString: $0) } == "deny")
        }
        let original = try String(contentsOf: source, encoding: .utf8)
        precondition(original == sourceText)

        let invalid = root.appendingPathComponent("commands-only")
        try Data("command = /usr/bin/false\n".utf8).write(to: invalid)
        do {
            try TerminalAppearance.store(from: invalid, at: destination)
            preconditionFailure("Imported a file with no supported appearance")
        } catch TerminalAppearance.ImportError.unsupported {}
        let previous = try String(contentsOf: destination, encoding: .utf8)
        precondition(previous.hasPrefix(imported))

        try Data(String(repeating: "foreground=112233\n", count: 3400).utf8).write(to: invalid)
        do {
            try TerminalAppearance.store(from: invalid, at: destination)
            preconditionFailure("Stored an overlay too large to reload")
        } catch TerminalAppearance.ImportError.invalidFile {}
        let afterRejectedImport = try String(contentsOf: destination, encoding: .utf8)
        precondition(afterRejectedImport == previous)

        let fifo = root.appendingPathComponent("fifo")
        precondition(mkfifo(fifo.path, 0o600) == 0)
        do {
            try TerminalAppearance.store(from: fifo, at: destination)
            preconditionFailure("Imported a FIFO")
        } catch TerminalAppearance.ImportError.invalidFile {}

        try TerminalAppearance.reset(at: destination)
        try TerminalAppearance.reset(at: destination)
        TerminalAppearance.withOverlay(at: destination) { precondition($0 == nil) }
        print("PASS appearance allowlist, revalidation, engine font/color/palette, clipboard policy, and reset")
    }
}

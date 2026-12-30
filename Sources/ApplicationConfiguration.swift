import Foundation

// The app and CLI edit the same loaded files. A reload validates all three
// before publishing any new preferences to windows, menus or editors.
@MainActor
final class ApplicationConfiguration {
    let directory: URL
    private let engine: TerminalEngine
    private var settings: SettingsFile?
    private var terminal: TerminalConfig?
    private(set) var general = GeneralPreferences()
    var editor: EditorPreferences { settings?.editor ?? EditorPreferences() }
    private(set) var startupIssue: String?

    var value: AppSettings {
        if let settings { return settings.value }
        // Terminal-only edits rebuild preferences from this same fallback.
        // Only a successful settings reload can restore access after a failure.
        var fallback = AppSettings()
        if startupIssue != nil {
            fallback.privacy = TerminalPrivacy(allowTerminalCLI: false, saveTerminalOutput: false)
        }
        return fallback
    }
    var commands: OpenCommands? { settings?.commands }
    var bindingsURL: URL { directory.appendingPathComponent("keybindings.jsonc") }
    var terminalURL: URL { directory.appendingPathComponent("ghostty.conf") }
    var terminalErrorHint: String {
        localized("Check the Ghostty settings in %@.", (terminalURL.path as NSString).abbreviatingWithTildeInPath)
    }

    init(directory: URL, engine: TerminalEngine, settings: SettingsFile?, terminal: TerminalConfig?,
         startupFailure: String?) {
        self.directory = directory
        self.engine = engine
        self.settings = settings
        self.terminal = terminal
        startupIssue = startupFailure ?? engine.configError
        general = value.preferences(engine.configError == nil ? terminal : nil)
    }

    func reload() throws {
        let next = try SettingsFile(directory: directory)
        let ghostty = try TerminalConfig(directory: directory)
        let prefs = next.value.preferences(ghostty)
        try applyTerminal(ghostty, prefs: prefs) {}
        settings = next
        terminal = ghostty
        general = prefs
        startupIssue = nil
    }

    func writeSettings(_ change: (inout AppSettings) -> Void) throws {
        guard let settings else { throw CocoaError(.fileReadCorruptFile) }
        try settings.update(change)
    }

    func saveKeys(_ keys: [String:String]) throws {
        try writeSettings { $0.shortcuts = keys }
    }

    func saveEditor(_ next: EditorPreferences) throws {
        guard let settings else { throw CocoaError(.fileReadCorruptFile) }
        try settings.saveEditor(next)
    }

    func savePreferences(_ next: GeneralPreferences) throws {
        let fontChanged = general.fontConfig != next.fontConfig
        if let original = terminal {
            let edited = original.edited(from: general, to: next)
            if edited.text != original.text {
                // A terminal control only owns ghostty.conf. Never publish an
                // unrelated general change that wasn't written to settings.jsonc.
                try applyTerminal(edited, prefs: general) { try edited.save(replacing: original) }
                terminal = edited
                general = value.preferences(edited)
                return
            }
        } else if next.terminalOptions != general.terminalOptions || fontChanged {
            throw CocoaError(.fileReadCorruptFile)
        }
        if fontChanged, let terminal {
            try terminal.checkUnchanged()
            try applyTerminal(terminal, prefs: next) { try writeSettings { $0.setPreferences(next) } }
        } else {
            try writeSettings { $0.setPreferences(next) }
        }
        general = next
    }

    func changeTheme(_ source: URL?) throws {
        guard let original = terminal else { throw CocoaError(.fileReadCorruptFile) }
        let edited = try original.replacingTheme(with: source)
        try applyTerminal(edited, prefs: general) { try edited.save(replacing: original) }
        terminal = edited
        general = value.preferences(edited)
    }

    private func applyTerminal(_ file: TerminalConfig, prefs: GeneralPreferences,
                               commit: () throws -> Void) throws {
        guard try engine.updateTerminal(file.text + "\n" + prefs.fontConfig, beforeApply: commit) else {
            throw NSError(domain: "Nomoo", code: 1, userInfo: [NSLocalizedDescriptionKey:
                engine.configError ?? terminalErrorHint])
        }
    }
}

import Foundation

// Run with the same sources as test-editor-menu.sh, substituting this file
// for EditorMenuSmoke.swift. No application or window is needed.
@main
struct ConfigurationFileSmoke {
    static func rejects(_ operation: () throws -> Void) {
        do { try operation(); preconditionFailure("Unexpectedly accepted an unsafe config change") }
        catch {}
    }

    static func main() throws {
        // Verify that every command can be described in the same scope that
        // the settings UI and CLI use to write it.
        let schema = URL(fileURLWithPath: "docs/schemas/keybindings.schema.json")
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: schema)) as! ConfigObject
        let groups = document["properties"] as! [String: ConfigObject]
        for id in NomooShortcuts.defaults.keys {
            let group = groups[ConfigDocuments.scope(id)]?["properties"] as? ConfigObject
            precondition(group?[id] != nil, "Missing shortcut in schema: \(id)")
        }
        for mode in GlassPreferences.ColorMode.allCases {
            let (app, _) = try ConfigDocuments.decode(["appearance": ["colorMode": mode.rawValue]], keys: [:])
            precondition(app.appearance.colorMode == mode)
        }
        rejects { _ = try ConfigDocuments.decode(["appearance": ["colorMode": "unknown"]], keys: [:]) }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let ghost = folder.appendingPathComponent("ghostty.conf")
        let json = folder.appendingPathComponent("settings.jsonc")
        let defaults = GeneralPreferences()
        func start() throws -> SettingsFile {
            try SettingsFile(directory: folder, legacy: folder, preferences: defaults, isolated: true)
        }
        func expect(_ url: URL, _ data: Data) throws {
            let bytes = try Data(contentsOf: url)
            precondition(bytes == data)
        }

        rejects { _ = try TerminalConfig(directory: folder) }
        rejects { _ = try SettingsFile(directory: folder) }
        precondition(!fm.fileExists(atPath: folder.path))
        var config = try TerminalConfig(directory: folder, migrating: defaults)
        let commands = folder.appendingPathComponent("open-commands.conf")
        try Data("missing separator".utf8).write(to: commands)
        rejects { _ = try start() }
        precondition(!fm.fileExists(atPath: json.path))
        try fm.removeItem(at: commands)

        let migration = folder.appendingPathComponent("migration")
        try fm.createDirectory(at: migration, withIntermediateDirectories: false)
        let old = migration.appendingPathComponent("settings.json")
        let oldEditor = migration.appendingPathComponent("monaco.jsonc")
        let image = migration.appendingPathComponent("wallpaper.png")
        try Data(#"{"language":"zh-Hans","general":{"inlineSingleVisibleTab":false},"shortcuts":{"splitRight":"alt+cmd+r"}}"#.utf8).write(to: old)
        try Data(#"{"settings":{"editor.tabSize":2},"keybindings":[{"key":"alt+cmd+r","command":"editor.action.deleteLines"},{"key":"cmd+k cmd+c","command":"editor.action.commentLine","when":"editorTextFocus"}]}"#.utf8).write(to: oldEditor)
        try Data([1,2,3]).write(to: image)
        let migrated = try SettingsFile(directory: migration, legacy: migration, preferences: defaults, isolated: true)
        precondition(migrated.editor.bindings.count == 1 && migrated.editor.bindings[0]["when"] == "editorTextFocus")
        precondition(migrated.editor.settings["editor.tabSize"] as? Int == 2 && !migrated.value.general.inlineSingleVisibleTab)
        precondition(migrated.value.shortcuts["splitRight"] == "alt+cmd+r")
        try expect(migration.appendingPathComponent("assets/wallpaper.png"), Data([1,2,3]))
        let backups = try fm.contentsOfDirectory(at: migration.appendingPathComponent("backups"), includingPropertiesForKeys: nil)
        precondition(backups.count == 1 && fm.fileExists(atPath: backups[0].appendingPathComponent("conflicts.jsonc").path))
        let keys = migration.appendingPathComponent("keybindings.jsonc")
        let contents = try Data(contentsOf: keys)
        let originalText = "// keep this\n{ \"font\": {\"size\": 15,}, }\n"
        try Data(originalText.utf8).write(to: migrated.url)
        let editedFile = try SettingsFile(directory: migration)
        try editedFile.update { $0.font.size = 16 }
        try expect(migrated.url, Data(originalText.replacingOccurrences(of: "15", with: "16").utf8))
        try expect(keys, contents)
        try editedFile.update { $0.font.size = 0 }
        let empty = try ConfigDocuments.parse(Data(contentsOf: migrated.url), name: "settings")
        precondition(empty.isEmpty)
        try Data(#"{"tab":{"splitRight":"cmd+d"}}"#.utf8).write(to: keys)
        rejects { _ = try SettingsFile(directory: migration) }
        rejects { try editedFile.update { $0.font.size = 18 } }

        // An invalid value must not pass validation by comparing equal to the default.
        for input in [#"{"editor":{"folding":1}}"#, #"{"editor":{"smoothScrolling":0}}"#] {
            let bad = try ConfigDocuments.parse(Data(input.utf8), name:"settings.jsonc")
            rejects { _ = try ConfigDocuments.decode(bad, keys: [:]) }
        }
        let badRule = ["key":"ctrl+alt+d", "command":"editor.action.deleteLines", "whne":"editorHasSelection"]
        rejects { _ = try ConfigDocuments.decode([:], keys: ["editor":["rules":[badRule]]]) }
        let (_, valid) = try ConfigDocuments.decode(["editor":["folding":false]], keys: [:])
        precondition(valid.settings["editor.folding"] as? Bool == false)

        let settings = try start()
        try settings.update { $0.general.shutdownSeconds = 5 }
        let initial = try Data(contentsOf: json)
        rejects { try settings.update { $0.general.shutdownSeconds = 0 } }
        try expect(json, initial)
        precondition(settings.value.general.shutdownSeconds == 5)
        let invalid = Data("{".utf8)
        try invalid.write(to: json)
        rejects { _ = try start() }
        rejects { try settings.update { $0.language = "en" } }
        try expect(json, invalid)
        try Data(#"{"privacy":{"allowTerminalCLI":false}}"#.utf8).write(to: json)
        let partial = try SettingsFile(directory: folder)
        precondition(!partial.value.privacy.allowTerminalCLI && partial.value.privacy.saveTerminalOutput)
        let link = URL(string: "https://example.org")!
        try partial.update { $0.openCommands = ["url = open {target}"] }
        rejects { try partial.update { $0.openCommands = ["url = open", "url = duplicate"] } }
        try partial.update { $0.general.shutdownSeconds = 7 }
        for settings in [partial, try SettingsFile(directory: folder)] {
            precondition(settings.commands.arguments(for: link, line: nil) == ["open", link.absoluteString])
        }
        let target = folder.appendingPathComponent("target")
        let alias = folder.appendingPathComponent("alias")
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: alias, withDestinationURL: target)
        let first = try SettingsFile(directory: alias, legacy: alias, preferences: defaults, isolated: true)
        try first.update { $0.font.size = 17 }
        let fromTarget = try SettingsFile(directory: target)
        precondition(fromTarget.value.font.size == 17)

        let file = folder.appendingPathComponent("settings-target")
        let copy = folder.appendingPathComponent("settings-copy")
        try initial.write(to: file)
        try initial.write(to: copy)
        try fm.removeItem(at: json)
        try fm.createSymbolicLink(at: json, withDestinationURL: file)
        let linked = try SettingsFile(directory: folder)
        try fm.removeItem(at: json)
        try fm.createSymbolicLink(at: json, withDestinationURL: copy)
        rejects { try linked.update { $0.font.size = 18 } }
        try expect(copy, initial)
        try SettingsFile(directory: folder).update { $0.font.size = 19 }
        let reloaded = try SettingsFile(directory: folder)
        precondition(reloaded.value.font.size == 19 && json.resolvingSymlinksInPath() == copy.resolvingSymlinksInPath())
        try expect(file, initial)

        let input = "# café\r\nmacos-option-as-alt = false\nkeybind = ctrl+k=clear_screen\r\n"
        try Data(input.utf8).write(to: ghost)
        try config.reload()
        let edited = config.edited(from: config.applying(to: defaults), to: defaults)
        precondition(edited.text == "# café\r\nkeybind = ctrl+k=clear_screen\r\nmacos-option-as-alt = true\r\n")
        let external = Data(input.decomposedStringWithCanonicalMapping.utf8)
        try external.write(to: ghost)
        rejects { try edited.save(replacing: config) }
        try expect(ghost, external)
        try config.reload()
        try config.edited(from: config.applying(to: defaults), to: defaults).save(replacing: config)
        try config.reload()
        precondition(config.text.utf8.elementsEqual(edited.text.decomposedStringWithCanonicalMapping.utf8))

        try Data(("\u{feff}" + input).utf8).write(to: ghost)
        try config.reload()
        precondition(config.text.utf8.elementsEqual(input.utf8), "Unexpected BOM in decoded configuration")
        try config.checkUnchanged()
        try config.edited(from: config.applying(to: defaults), to: defaults).save(replacing: config)
        try expect(ghost, Data(("\u{feff}" + edited.text).utf8))
        let original = config.text
        try Data([0xff]).write(to: ghost)
        rejects { try config.reload() }
        precondition(config.text == original)
        try expect(ghost, Data([0xff]))
        let large = Data(repeating: 35, count: 1024 * 1024)
        try large.write(to: ghost)
        try config.reload()
        var changed = defaults
        changed.terminalOptions = ["copy-on-select": "none"]
        rejects { try config.edited(from: defaults, to: changed).save(replacing: config) }
        try expect(ghost, large)
        let extended = ConfigurationFile(ghost, limit: 2 * 1024 * 1024)
        try extended.write(large + Data([10]), replacing: large)
        rejects { try config.reload() }
        let bytes = try extended.read()
        precondition(bytes.count == large.count + 1)
        print("PASS config startup, reload, validation, symlinks, byte conflicts and mixed newlines")
    }
}

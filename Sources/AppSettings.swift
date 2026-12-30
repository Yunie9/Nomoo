import Darwin
import Foundation

struct TerminalPrivacy: Codable, Equatable {
    var allowTerminalCLI = true
    var saveTerminalOutput = true
}

struct AppSettings: Codable {
    var language = AppLanguage.current.rawValue
    struct Behavior: Codable {
        var titleMode = GeneralPreferences.TitleMode.automatic
        var inheritDirectory = true
        var confirmTerminal = true
        var showHints = true
        var sidebarVisible = true
        var autoCollapseSingleVisibleTab = true
        var inlineSingleVisibleTab = true
        var useExternal = false
        var gracefulShutdown = true
        var askBeforeForce = true
        var shutdownSeconds = 5
        var wrapLines = true
    }
    struct Font: Codable {
        var family = ""
        var size = 0
        var extraLineHeightPercent = 0
        var thicken = false
        var ligatures = true
    }
    var shortcuts = NomooShortcuts.defaults
    var notifications = NoticePreferences()
    var privacy = TerminalPrivacy()
    var general = Behavior()
    var font = Font()
    var appearance = GlassPreferences()
    var openCommands = [
        "# url = /usr/bin/open -a Safari {target}",
        "# .swift, .rs = code --goto \"{target}:{line}\"",
        "# .md = /usr/bin/open -a Typora {target}"
    ]
    var preferredApps = [String: String]()

    var commandText: String { openCommands.joined(separator: "\n") }

    func preferences(_ terminal: TerminalConfig?) -> GeneralPreferences {
        var prefs = terminal?.applying(to: GeneralPreferences()) ?? GeneralPreferences()
        prefs.notifications = notifications
        prefs.privacy = privacy
        prefs.titleMode = general.titleMode
        prefs.inheritDirectory = general.inheritDirectory
        prefs.confirmTerminal = general.confirmTerminal
        prefs.showHints = general.showHints
        prefs.sidebarVisible = general.sidebarVisible
        prefs.autoCollapseSingleVisibleTab = general.autoCollapseSingleVisibleTab
        prefs.inlineSingleVisibleTab = general.inlineSingleVisibleTab
        prefs.useExternal = general.useExternal
        prefs.gracefulShutdown = general.gracefulShutdown
        prefs.askBeforeForce = general.askBeforeForce
        prefs.shutdownSeconds = general.shutdownSeconds
        prefs.wrapLines = general.wrapLines
        prefs.fontSize = font.size
        var options = prefs.terminalOptions ?? [:]
        options["font-family"] = font.family.isEmpty ? nil : font.family
        options["font-thicken"] = font.thicken ? "true" : nil
        options["font-feature"] = font.ligatures ? nil : "-liga"
        options["adjust-cell-height"] = font.extraLineHeightPercent == 0 ? nil : "\(font.extraLineHeightPercent)%"
        prefs.terminalOptions = options.isEmpty ? nil : options
        return prefs
    }

    mutating func setPreferences(_ prefs: GeneralPreferences) {
        notifications = prefs.notifications
        privacy = prefs.privacy
        general = Behavior(titleMode: prefs.titleMode, inheritDirectory: prefs.inheritDirectory,
            confirmTerminal: prefs.confirmTerminal, showHints: prefs.showHints, sidebarVisible: prefs.sidebarVisible,
            autoCollapseSingleVisibleTab: prefs.autoCollapseSingleVisibleTab, inlineSingleVisibleTab: prefs.inlineSingleVisibleTab,
            useExternal: prefs.useExternal, gracefulShutdown: prefs.gracefulShutdown,
            askBeforeForce: prefs.askBeforeForce, shutdownSeconds: prefs.shutdownSeconds, wrapLines: prefs.wrapLines)
        let style = prefs.contentStyle
        font = Font(family: style.family, size: style.size, extraLineHeightPercent: style.height,
                    thicken: style.thick, ligatures: style.ligatures)
    }

    fileprivate func validate() throws {
        guard AppLanguage(rawValue: language) != nil,
              [0, 5, 10, 15, 20, 30].contains(font.extraLineHeightPercent),
              (1...30).contains(general.shutdownSeconds),
              (0...100).contains(appearance.transparency),
              (0...100).contains(appearance.opacity),
              (0...100).contains(appearance.strength),
              (0...48).contains(appearance.blur),
              (0...64).contains(appearance.windowBlur),
              (0...0xffffff).contains(appearance.tint),
              (0...0xffffff).contains(appearance.customTint),
              font.size == 0 || (9...32).contains(font.size) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}

// Keep the destination of a dotfile symlink stable between reading and
// writing. Compare the bytes, including edits invisible to String equality.
struct ConfigurationFile {
    private let limit: Int
    let url: URL
    private let destination: URL

    init(_ url: URL, limit: Int = 1024 * 1024) {
        self.url = url
        self.limit = limit
        // The final component may not exist yet on first launch.
        destination = url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).resolvingSymlinksInPath()
    }

    func read() throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= limit else { throw CocoaError(.fileReadTooLarge) }
        let data = try input.read(upToCount: Int(info.st_size) + 1) ?? Data()
        guard data.count == info.st_size else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    func text() throws -> String {
        guard let text = String(data: try read(), encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return text
    }

    func checkUnchanged(_ original: Data) throws {
        guard url.resolvingSymlinksInPath() == destination, try read() == original else {
            throw NSError(domain: "Nomoo", code: 1, userInfo: [NSLocalizedDescriptionKey:
                localized("The config changed on disk. Reload it before editing settings.")])
        }
    }

    func write(_ data: Data, replacing original: Data? = nil) throws {
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        if let original {
            try checkUnchanged(original)
            try data.write(to: destination, options: .atomic)
        } else {
            try data.write(to: url, options: .withoutOverwriting)
        }
    }
}

final class SettingsFile {
    private let storage: ConfigurationFile
    private let bindings: ConfigurationFile
    var url: URL { storage.url }
    private(set) var value = AppSettings()
    private(set) var editor = EditorPreferences()
    private(set) var commands = OpenCommands()
    private var original = Data()
    private var keyBytes = Data()

    private init(folder: URL) {
        storage = ConfigurationFile(folder.appendingPathComponent("settings.jsonc"), limit: 2 * 1024 * 1024)
        bindings = ConfigurationFile(folder.appendingPathComponent("keybindings.jsonc"), limit: 2 * 1024 * 1024)
    }

    convenience init(directory: URL) throws {
        self.init(folder: directory)
        try load()
    }

    private func load() throws {
        do { original = try storage.read() }
        catch { throw ConfigProblem("settings.jsonc · \(error.localizedDescription)") }
        do { keyBytes = try bindings.read() }
        catch { throw ConfigProblem("keybindings.jsonc · \(error.localizedDescription)") }
        let settings = try ConfigDocuments.parse(original, name: "settings.jsonc")
        let keys = try ConfigDocuments.parse(keyBytes, name: "keybindings.jsonc")
        (value,editor) = try ConfigDocuments.decode(settings, keys: keys)
        try value.validate()
        commands = try OpenCommands(value.commandText)
    }

    private func legacySettings(_ data: Data) throws -> AppSettings {
        // Fill omitted fields so a minimal hand-written config is valid.
        let encoded = try JSONEncoder().encode(AppSettings())
        guard var base = try JSONSerialization.jsonObject(with: encoded) as? [String: Any],
              var input = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let shortcuts = (input.removeValue(forKey: "shortcuts") ?? [:]) as? [String: String] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        base["shortcuts"] = try NomooShortcuts.upgrading(shortcuts,
            editorFile: url.deletingLastPathComponent().appendingPathComponent("monaco.jsonc"))
        for (key, field) in input {
            guard base[key] != nil else { throw CocoaError(.fileReadCorruptFile) }
            if let dict = field as? [String: Any], let previous = base[key] as? [String: Any] {
                if key != "preferredApps", !Set(dict.keys).isSubset(of: previous.keys) {
                    throw CocoaError(.fileReadCorruptFile)
                }
                base[key] = previous.merging(dict) { _, new in new }
            } else { base[key] = field }
        }
        return try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: base))
    }

    private func importDefaults(directory: URL, legacy: URL, preferences: GeneralPreferences, isolated: Bool) throws -> AppSettings {
        let fm = FileManager.default
        var imported = value
        imported.shortcuts = try NomooShortcuts.upgrading([:], editorFile:directory.appendingPathComponent("monaco.jsonc"))
        imported.setPreferences(preferences)
        let glass = legacy.appendingPathComponent("glass.json")
        if fm.fileExists(atPath: glass.path) {
            imported.appearance = try JSONDecoder().decode(GlassPreferences.self, from: ConfigurationFile(glass).read())
        }
        let commands = legacy.appendingPathComponent("open-commands.conf")
        if fm.fileExists(atPath: commands.path) {
            imported.openCommands = try ConfigurationFile(commands).text().components(separatedBy: "\n")
        }
        if !isolated {
            for (key, path) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix("openWith.") {
                imported.preferredApps[key] = path as? String
            }
        }
        return imported
    }

    convenience init(directory: URL, legacy: URL, preferences: GeneralPreferences, isolated: Bool) throws {
        self.init(folder: directory)
        let fm = FileManager.default
        let assets = directory.appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: assets, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if fm.fileExists(atPath: url.path) {
            try load()
            return
        }

        let old = directory.appendingPathComponent("settings.json")
        let monaco = directory.appendingPathComponent("monaco.jsonc")
        let wallpaper = directory.appendingPathComponent("wallpaper.png")
        let oldFiles = [old, monaco, wallpaper].filter { fm.fileExists(atPath: $0.path) }
        let oldData = try oldFiles.contains(old) ? ConfigurationFile(old).read() : nil
        let editorData = try oldFiles.contains(monaco) ? ConfigurationFile(monaco, limit: 2 * 1024 * 1024).read() : nil
        let app = try oldData.map(legacySettings)
            ?? importDefaults(directory: directory, legacy: legacy, preferences: preferences, isolated: isolated)
        try app.validate()
        _ = try OpenCommands(app.commandText)
        var model = EditorPreferences(keys: app.shortcuts)
        var conflicts = [ConfigObject]()
        if let editorData {
            var source = try ConfigDocuments.parse(editorData, name: "monaco.jsonc")
            if let rules = source["keybindings"] as? [ConfigObject] {
                source["keybindings"] = rules.filter { rule in
                    guard let command = rule["command"] as? String, !command.hasPrefix("-"),
                          let raw = rule["key"] as? String, let key = EditorPreferences.shortcut(raw),
                          NomooShortcuts.conflicts(key, with: model.reservedKeys) else { return true }
                    conflicts.append(rule)
                    return false
                }
            }
            model = try EditorPreferences.load(JSONSerialization.data(withJSONObject: source), keys: app.shortcuts)
            guard model.skipped == 0 else { throw ConfigProblem("monaco.jsonc · keybindings") }
        }
        let next = try ConfigDocuments.settings(app, model)
        let keys = ConfigDocuments.bindings(app, model)
        _ = try ConfigDocuments.decode(next, keys: keys)
        let data = try ConfigDocuments.encode(next)
        let keysData = try ConfigDocuments.encode(keys)
        let backup = directory.appendingPathComponent("backups/" + UUID().uuidString)
        if !oldFiles.isEmpty {
            try fm.createDirectory(at: backup, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for file in oldFiles {
                let target = backup.appendingPathComponent(file.lastPathComponent)
                if file == old, let oldData { try oldData.write(to: target, options: .withoutOverwriting) }
                else if file == monaco, let editorData { try editorData.write(to: target, options: .withoutOverwriting) }
                else { try fm.copyItem(at: file, to: target) }
            }
            if !conflicts.isEmpty {
                try ConfigDocuments.encode(["editor": ["rules": conflicts]])
                    .write(to: backup.appendingPathComponent("conflicts.jsonc"), options: .withoutOverwriting)
            }
        }
        let image = fm.fileExists(atPath: wallpaper.path) ? wallpaper : legacy.appendingPathComponent("wallpaper.png")
        let target = assets.appendingPathComponent("wallpaper.png")
        if fm.fileExists(atPath: image.path), !fm.fileExists(atPath: target.path) {
            try fm.copyItem(at: image, to: target)
        }
        if let oldData { try ConfigurationFile(old).checkUnchanged(oldData) }
        if let editorData { try ConfigurationFile(monaco, limit: 2 * 1024 * 1024).checkUnchanged(editorData) }
        // Publish settings last. A crash after writing bindings can resume if the bytes match.
        if fm.fileExists(atPath: bindings.url.path) {
            try bindings.checkUnchanged(keysData)
        } else { try bindings.write(keysData) }
        try storage.write(data)
        try load()
        for file in oldFiles {
            let saved = backup.appendingPathComponent(file.lastPathComponent)
            guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  fm.contentsEqual(atPath: file.path, andPath: saved.path),
                  file != wallpaper || fm.contentsEqual(atPath: file.path, andPath: target.path) else { continue }
            try? fm.removeItem(at: file)
        }
    }

    func checkUnchanged() throws {
        try storage.checkUnchanged(original)
        try bindings.checkUnchanged(keyBytes)
    }

    func update(_ change: (inout AppSettings) -> Void) throws {
        var next = value
        change(&next)
        var model = editor
        if next.shortcuts != value.shortcuts {
            next.shortcuts = try NomooShortcuts.validated(next.shortcuts)
            model.reservedKeys = NomooShortcuts.reserved(next.shortcuts)
        }
        try save(next, model)
    }

    func saveEditor(_ next: EditorPreferences) throws { try save(value, next) }

    private func save(_ next: AppSettings, _ model: EditorPreferences) throws {
        try checkUnchanged()
        try next.validate()
        let parsed = next.openCommands == value.openCommands ? commands : try OpenCommands(next.commandText)
        let settings = try ConfigDocuments.settings(next, model)
        let keys = ConfigDocuments.bindings(next, model)
        let settingsChanged = try !NSDictionary(dictionary: settings).isEqual(to: ConfigDocuments.settings(value, editor))
        let keysChanged = !NSDictionary(dictionary: keys).isEqual(to: ConfigDocuments.bindings(value, editor))
        if keysChanged { _ = try ConfigDocuments.decode(settings, keys: keys) }
        let data = try settingsChanged ? ConfigDocuments.encode(settings, original: original) : original
        let newKeys = try keysChanged ? ConfigDocuments.encode(keys, original: keyBytes) : keyBytes
        if keysChanged { try bindings.write(newKeys, replacing: keyBytes) }
        do {
            if settingsChanged { try storage.write(data, replacing: original) }
        } catch {
            if keysChanged { try bindings.write(keyBytes, replacing: newKeys) }
            throw error
        }
        original = data
        keyBytes = newKeys
        value = next
        commands = parsed
        editor = model
    }
}

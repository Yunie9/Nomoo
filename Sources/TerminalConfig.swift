import Foundation

/// Native Ghostty directives, independent of the standalone Ghostty app.
struct TerminalConfig {
    static let directory = NomooProfile.current.configDirectory

    static func displayPath(_ filename: String) -> String {
        (directory.appendingPathComponent(filename).path as NSString).abbreviatingWithTildeInPath
    }

    static let defaults = [
        ("macos-option-as-alt", "true"),
        ("window-inherit-working-directory", "true"),
        ("copy-on-select", "clipboard")
    ]
    private let storage: ConfigurationFile
    private let hasBOM: Bool
    var file: URL { storage.url }
    private(set) var text: String
    private var bytes: Data { Data((hasBOM ? "\u{feff}" + text : text).utf8) }

    init(directory: URL) throws {
        storage = ConfigurationFile(directory.appendingPathComponent("ghostty.conf"))
        let data = try storage.read()
        // Foundation's BOM handling varies across OS versions. Strip exactly
        // one signature and preserve every remaining byte for conflict checks.
        hasBOM = data.starts(with: [0xef, 0xbb, 0xbf])
        let payload = data.dropFirst(hasBOM ? 3 : 0)
        let decoded = String(decoding: payload, as: UTF8.self)
        guard decoded.utf8.elementsEqual(payload) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        text = decoded
    }

    init(directory: URL, migrating preferences: GeneralPreferences, oldTheme: URL? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let config = ConfigurationFile(directory.appendingPathComponent("ghostty.conf"))
        if !fm.fileExists(atPath: config.url.path) {
            let localTheme = directory.appendingPathComponent(TerminalAppearance.filename)
            let theme = [localTheme, oldTheme].compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
            let legacy = directory.appendingPathComponent("config")
            var behavior = preferences
            behavior.fontSize = 0
            behavior.terminalOptions = preferences.terminalOptions?.filter { !GeneralPreferences.fontKeys.contains($0.key) }
            let initial = fm.fileExists(atPath: legacy.path) ? try ConfigurationFile(legacy).text() : """
            # Nomoo · Ghostty
            # Settings → Terminal → Reload Config
            # 设置 → 终端 → 重新加载配置

            """ + "\n" + behavior.ghosttyConfig
            let imported = try theme.map { try Self.themeBlock($0) } ?? ""
            try config.write(Data((imported + initial).utf8))
        }
        try self.init(directory: directory)
    }

    private static let beginTheme = "# BEGIN Nomoo imported appearance\n"
    private static let endTheme = "# END Nomoo imported appearance\n"

    private static func themeBlock(_ source: URL) throws -> String {
        let safe = try TerminalAppearance.read(source, clearInheritedFonts: true)
        return beginTheme + safe + endTheme
    }

    var withoutTheme: Self { (try? replacingTheme(with: nil)) ?? self }

    func replacingTheme(with source: URL?) throws -> Self {
        var result = self
        if text.hasPrefix(Self.beginTheme) {
            guard let end = text.range(of: Self.endTheme) else { throw CocoaError(.fileReadCorruptFile) }
            result.text = String(text[end.upperBound...])
        }
        if let source { result.text = try Self.themeBlock(source) + result.text }
        return result
    }

    private static func setting(_ line: String) -> (String, String)? {
        guard let i = line.firstIndex(of: "=") else { return nil }
        let name = line[..<i].trimmingCharacters(in: .whitespaces)
        guard !name.hasPrefix("#") else { return nil }
        var value = line[line.index(after: i)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, value.first == "\"", value.last == "\"" {
            value = String(value.dropFirst().dropLast())
        }
        return (name, value)
    }

    func applying(to original: GeneralPreferences) -> GeneralPreferences {
        var prefs = original
        var options = [String: String]()
        var size = 0
        for line in text.split(whereSeparator: \.isNewline) {
            guard let (key, value) = Self.setting(String(line)) else { continue }
            if key == "font-size" {
                size = Int(value).flatMap { (9...32).contains($0) ? $0 : nil } ?? 0
            } else if let entry = Self.defaults.first(where: { $0.0 == key }) {
                let normalized = key == "copy-on-select" && value == "true" ? "clipboard" : value
                options[key] = normalized == entry.1 || normalized.isEmpty ? nil : normalized
            } else if key == "font-family" {
                if value.isEmpty { options[key] = nil }
                else if options[key] == nil { options[key] = value }
            } else if key == "font-feature" {
                if value == "-liga" { options[key] = value }
                if value.isEmpty { options[key] = nil }
            } else if let option = TerminalOptions.options.first(where: { $0.key == key }) {
                options[key] = option.choices.contains { $0.value == value && !value.isEmpty } ? value : nil
            }
        }
        prefs.fontSize = size
        prefs.terminalOptions = options.isEmpty ? nil : options
        return prefs
    }

    mutating func reload() throws { self = try Self(directory: file.deletingLastPathComponent()) }

    func checkUnchanged() throws {
        try storage.checkUnchanged(bytes)
    }

    // Rewrite only controls that changed. Preserve comments, unrelated keys and
    // repeated directives such as palette, keybind and font fallbacks.
    func edited(from old: GeneralPreferences, to new: GeneralPreferences) -> Self {
        var changed = Set<String>()
        let base = old.terminalOptions ?? [:], next = new.terminalOptions ?? [:]
        for key in Set(base.keys).union(next.keys) where base[key] != next[key] { changed.insert(key) }
        changed.subtract(GeneralPreferences.fontKeys)
        guard !changed.isEmpty else { return self }
        let newline = text.first(where: \.isNewline).map(String.init) ?? "\n"
        var updated = ""
        // Files edited by different tools can contain mixed LF and CRLF.
        // Keep every untouched line, including its original line ending.
        text.enumerateSubstrings(in: text.startIndex..., options: .byLines) { line, _, range, _ in
            if let line, let (key, _) = Self.setting(line), changed.contains(key) { return }
            updated += text[range]
        }
        for line in new.ghosttyConfig.components(separatedBy: "\n") {
            guard let (key, _) = Self.setting(line), changed.contains(key) else { continue }
            if let last = updated.last, !last.isNewline { updated += newline }
            updated += line + newline
        }
        var result = self
        result.text = updated
        return result
    }

    func save(replacing original: Self) throws {
        guard file == original.file else { throw CocoaError(.fileWriteUnknown) }
        try original.storage.write(bytes, replacing: original.bytes)
    }
}

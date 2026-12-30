import Foundation

typealias ConfigObject = [String: Any]

struct ConfigProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum ConfigDocuments {
    // These are storage groups, not a second shortcut dispatcher.
    static func scope(_ id: String) -> String {
        if NomooShortcuts.activityIDs.contains(id) { return "activity" }
        if ["zoomIn","zoomOut","zoomReset"].contains(id) { return "terminal" }
        if id.hasPrefix("nomoo.") || NomooShortcuts.documentIDs.contains(id) { return "editor" }
        if id.lowercased().contains("workspace") || ["setRoot","showHistory","toggleSidebar"].contains(id) { return "workspace" }
        if id.lowercased().contains("desk") || id.lowercased().contains("pane") || id.hasPrefix("split") { return "desk" }
        if id.lowercased().contains("tab") || id == "closeFocusedItem" { return "tab" }
        return "global"
    }

    static func bindings(_ app: AppSettings, _ editor: EditorPreferences) -> ConfigObject {
        var result = [String: ConfigObject]()
        for (id, key) in app.shortcuts where key != NomooShortcuts.defaults[id] {
            result[scope(id), default: [:]][id] = key
        }
        if !editor.bindings.isEmpty { result["editor", default: [:]]["rules"] = editor.bindings }
        return result
    }

    private static let groups = [
        "workspace": ["titleMode", "inheritDirectory"],
        "sidebar": ["sidebarVisible", "autoCollapseSingleVisibleTab", "inlineSingleVisibleTab"],
        "terminal": ["confirmTerminal", "gracefulShutdown", "askBeforeForce", "shutdownSeconds"],
        "general": ["showHints"],
        "editor": ["wrapLines"],
        "openWith": ["useExternal"]
    ]

    private static func fields(_ app: AppSettings) throws -> ConfigObject {
        var root = try JSONSerialization.jsonObject(with: JSONEncoder().encode(app)) as! ConfigObject
        let general = root.removeValue(forKey: "general") as! ConfigObject
        root.removeValue(forKey: "shortcuts")
        for (group, names) in groups { root[group] = general.filter { names.contains($0.key) } }
        var open = root["openWith"] as! ConfigObject
        for name in ["openCommands","preferredApps"] { open[name] = root.removeValue(forKey: name) }
        root["openWith"] = open
        return root
    }

    private static let defaults: ConfigObject = {
        var app = AppSettings()
        app.language = AppLanguage.system.rawValue
        return try! fields(app)
    }()

    static func settings(_ app: AppSettings, _ editor: EditorPreferences) throws -> ConfigObject {
        var result = try fields(app)
        for (key, value) in defaults {
            if let dict = result[key] as? ConfigObject, let baseline = value as? ConfigObject {
                let diff = dict.filter { !(($0.value as AnyObject).isEqual(baseline[$0.key])) }
                result[key] = diff.isEmpty ? nil : diff
            } else if (value as AnyObject).isEqual(result[key]) { result[key] = nil }
        }
        var options = result["editor"] as? ConfigObject ?? [:]
        for (key, value) in editor.settings where !(value as AnyObject).isEqual(EditorPreferences.defaults[key]) {
            let name = key.hasPrefix("editor.") ? String(key.dropFirst(7)) : key
            options[name] = value
        }
        if !options.isEmpty { result["editor"] = options }
        if !editor.formatterCommands.isEmpty { result["formatters"] = editor.formatterCommands }
        return result
    }

    static func decode(_ settings: ConfigObject, keys: ConfigObject) throws -> (AppSettings,EditorPreferences) {
        var input = settings
        let options = input["editor"] as? ConfigObject ?? [:]
        var raw = ConfigObject()
        for (key, value) in options where key != "wrapLines" {
            raw[key.hasPrefix("[") ? key : "editor." + key] = value
        }
        if input["editor"] != nil {
            guard input["editor"] is ConfigObject else { throw ConfigProblem("settings.jsonc · editor") }
            input["editor"] = options.filter { $0.key == "wrapLines" }
        }
        let commands = input.removeValue(forKey: "formatters") ?? [String]()
        guard let lines = commands as? [String] else { throw ConfigProblem("settings.jsonc · formatters") }
        var root = defaults
        for (name, value) in input {
            guard let base = defaults[name] else { throw ConfigProblem("settings.jsonc · \(name)") }
            if let dict = base as? ConfigObject {
                guard let fields = value as? ConfigObject else { throw ConfigProblem("settings.jsonc · \(name)") }
                for field in fields.keys where dict[field] == nil { throw ConfigProblem("settings.jsonc · \(name).\(field)") }
                root[name] = dict.merging(fields) { _, new in new }
            } else { root[name] = value }
        }
        var general = ConfigObject()
        for (group, names) in groups {
            guard let fields = root.removeValue(forKey: group) as? ConfigObject else { throw ConfigProblem(group) }
            for name in names { general[name] = fields[name] }
            if group == "openWith" {
                root["preferredApps"] = fields["preferredApps"]
                root["openCommands"] = fields["openCommands"]
            }
        }
        root["general"] = general
        var native = [String:String]()
        var rules = [ConfigObject]()
        for (group, value) in keys {
            guard ["global","workspace","desk","tab","terminal","editor","activity"].contains(group),
                  var fields = value as? ConfigObject else { throw ConfigProblem("keybindings.jsonc · \(group)") }
            if group == "editor", let custom = fields.removeValue(forKey:"rules") {
                guard let list = custom as? [ConfigObject] else { throw ConfigProblem("keybindings.jsonc · editor.rules") }
                rules = list
            }
            for (id, binding) in fields {
                guard NomooShortcuts.defaults[id] != nil, scope(id) == group, let key = binding as? String else {
                    throw ConfigProblem("keybindings.jsonc · \(group).\(id)")
                }
                native[id] = key
            }
        }
        // A new menu default must not invalidate a user's existing Monaco chord.
        let editorStrokes = Set(rules.flatMap { rule -> [String] in
            guard let command = rule["command"] as? String, !command.hasPrefix("-"),
                  let raw = rule["key"] as? String, let key = EditorPreferences.shortcut(raw) else { return [] }
            return key.split(separator: " ").map(String.init)
        })
        do { root["shortcuts"] = try NomooShortcuts.validated(native, editorStrokes: editorStrokes) }
        catch { throw ConfigProblem("keybindings.jsonc · \(error.localizedDescription)") }
        let app: AppSettings
        do {
            app = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: root))
        } catch let DecodingError.typeMismatch(_, context), let DecodingError.dataCorrupted(context),
                let DecodingError.valueNotFound(_, context), let DecodingError.keyNotFound(_, context) {
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            throw ConfigProblem("settings.jsonc · \(path) · \(context.debugDescription)")
        }
        var editor = EditorPreferences(raw, rules, keys: app.shortcuts)
        if let key = editor.invalidSetting {
            throw ConfigProblem("settings.jsonc · \(key)")
        }
        guard editor.skipped == 0 else { throw ConfigProblem("keybindings.jsonc · editor.rules") }
        try editor.setFormatters(lines)
        return (app, editor)
    }

    static func parse(_ data: Data, name: String) throws -> ConfigObject {
        do {
            guard let object = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? ConfigObject,
                  JSONSerialization.isValidJSONObject(object) else { throw CocoaError(.fileReadCorruptFile) }
            return object
        } catch {
            let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
            throw ConfigProblem("\(name) · \(reason)")
        }
    }

    static func encode(_ object: ConfigObject, original: Data? = nil) throws -> Data {
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        guard let original, let text = String(data: original, encoding: .utf8) else { return bytes + Data([10]) }
        // Retain comments even when a reset removes their associated property.
        if let previous = try? parse(original, name: ""),
           let patched = try replacingScalar(in: text, from: previous, to: object) { return patched }
        guard text.contains("//") || text.contains("/*") else { return bytes + Data([10]) }
        let tokens = try NSRegularExpression(pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|//[^\r\n]*|/\*[\s\S]*?\*/"#)
        let comments = tokens.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> String? in
            let token = (text as NSString).substring(with: match.range)
            return token.hasPrefix("/") ? token + "\n" : nil
        }.joined()
        return Data(comments.utf8) + bytes + Data([10])
    }

    // Most UI changes edit one existing scalar. Patch its token only if
    // parsing the result confirms the exact intended document.
    private static func replacingScalar(in text: String, from old: ConfigObject, to next: ConfigObject) throws -> Data? {
        func changed(_ lhs: ConfigObject, _ rhs: ConfigObject) -> (String, Any)? {
            guard lhs.keys == rhs.keys else { return nil }
            let keys = rhs.keys.filter { !(rhs[$0] as AnyObject).isEqual(lhs[$0]) }
            guard keys.count == 1, let key = keys.first, let value = rhs[key] else { return nil }
            if let a = lhs[key] as? ConfigObject, let b = value as? ConfigObject { return changed(a, b) }
            return value is [Any] ? nil : (key, value)
        }
        guard let (key, value) = changed(old, next) else { return nil }
        let name = NSRegularExpression.escapedPattern(for: key)
        let pattern = #""\#(name)"\s*:\s*("(?:\\.|[^"\\])*"|true|false|-?[0-9.eE+]+)"#
        let expression = try NSRegularExpression(pattern: pattern)
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let match = matches.first, let range = Range(match.range(at: 1), in: text) else { return nil }
        let token = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        let data = Data(text.replacingCharacters(in: range, with: String(decoding: token, as: UTF8.self)).utf8)
        guard let decoded = try? parse(data, name: ""), NSDictionary(dictionary: decoded).isEqual(to: next) else { return nil }
        return data
    }
}

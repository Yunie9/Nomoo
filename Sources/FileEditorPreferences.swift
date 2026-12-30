import Foundation
import CoreFoundation

enum NomooShortcuts {
    typealias Action = (String, String, String)
    typealias Group = (String, [Action])

    private static let standard: [Group] = [
        ("Application and Workspace", [
            ("newWindow","New Window","cmd+n"),
            ("showSettings","Settings…","cmd+,"),
            ("reloadSettings","Reload Config","shift+cmd+,"),
            ("terminate","Quit Nomoo","cmd+q"),
            ("chooseWorkspace","New Workspace","shift+cmd+n"),
            ("renameWorkspace","Rename Workspace…","ctrl+shift+cmd+r"),
            ("showHistory","Workspace History…","shift+cmd+h"),
            ("closeWorkspace","Close Workspace","ctrl+cmd+w"),
            ("previousWorkspace","Previous Workspace","alt+cmd+["),
            ("nextWorkspace","Next Workspace","alt+cmd+]"),
            ("toggleSidebar","Show or Hide Sidebar","cmd+b"),
            ("showActivity","Activity","shift+cmd+a"),
            ("jumpToUnread","Go to Unread Terminal","shift+cmd+u"),
        ]),
        ("Desk and Tab", [
            ("newDesk","New Desk","shift+cmd+t"),
            ("newTab","New Tab","cmd+t"),
            ("editTab","Edit Tab Title and Status…","cmd+i"),
            ("splitRight","Split Right","cmd+d"),
            ("splitDown","Split Down","shift+cmd+d"),
            ("nextPane","Focus Next Pane","alt+cmd+p"),
            ("closeFocusedItem","Close","cmd+w"),
            ("previousDesk","Previous Desk","cmd+["),
            ("nextDesk","Next Desk","cmd+]"),
            ("previousTab","Previous Tab","shift+cmd+["),
            ("nextTab","Next Tab","shift+cmd+]"),
        ]),
        ("Edit and View", [
            ("undo","Undo","cmd+z"),
            ("redo","Redo","shift+cmd+z"),
            ("cut","Cut","cmd+x"),
            ("copy","Copy","cmd+c"),
            ("paste","Paste","cmd+v"),
            ("selectAll","Select All","cmd+a"),
            ("zoomIn","Increase Terminal Font Size","cmd+="),
            ("zoomOut","Decrease Terminal Font Size","cmd+-"),
            ("zoomReset","Reset Terminal Font Size","cmd+0"),
        ]),
        ("Navigation and Files", [
            ("recentFiles","Recent Files","cmd+e"),
            ("quickFile","Quick Open File","double-shift"),
            ("lastLocation","Last Edit Location","shift+cmd+backspace"),
            ("goBack","Go Back","alt+cmd+left"),
            ("goForward","Go Forward","alt+cmd+right"),
            ("showFiles","Show Workspace Files","shift+cmd+e"),
            ("chooseFile","Open File…","cmd+o"),
            ("closeTools","Close Tool Panel","shift+cmd+w"),
            ("panelLine","Go to Line","cmd+l"),
        ]),
        ("Editor and Preview", [
            ("find","Find","cmd+f"),
            ("save","Save","cmd+s"),
            ("preview","Toggle Preview","shift+cmd+m"),
            ("outline","Markdown Outline","shift+cmd+o"),
            ("previousTabAlt","Previous Tab (alternate)","ctrl+shift+tab"),
            ("nextTabAlt","Next Tab (alternate)","ctrl+tab"),
            ("confirm","Confirm Close","ctrl+w"),
            ("nomoo.format","Format Document or Selection","alt+cmd+l"),
            ("nomoo.previousWord","Previous Word Match","ctrl+alt+up"),
            ("nomoo.nextWord","Next Word Match","ctrl+alt+down"),
        ]),
    ]

    static let filePanelIDs:Set<String> = ["filesParent","filesEnter","filesFolder","filesRefresh","filesExternal","filesReveal"]
    private static let additional: [Group] = [
        ("Files", [
            ("filesParent","Parent Folder","cmd+up"),
            ("filesEnter","Open Selection","cmd+down"),
            ("filesFolder","Go to Folder…","shift+cmd+g"),
            ("filesRefresh","Refresh Files","cmd+r"),
            ("filesExternal","Open Externally","cmd+enter"),
            ("filesReveal","Reveal in File Tree","alt+cmd+j"),
        ]),
        ("Commands and Workspace", [
            ("commands","Show Commands…","shift+cmd+p"),
            ("shortcutSettings","Keyboard Shortcuts…","alt+cmd+,"),
            ("quickFileKey","Quick Open File","cmd+p"),
            ("newWorkspaceFromFolder","New Workspace from Folder…","ctrl+cmd+o"),
            ("setRoot","Set Root Directory…","ctrl+shift+cmd+o"),
            ("revealFile","Show in Finder","shift+cmd+j"),
            ("toggleWorkspace","Expand or Collapse Workspace","ctrl+cmd+["),
            ("toggleDeskDisclosure","Expand or Collapse Desk","ctrl+alt+cmd+]"),
            ("toggleDesk","Show or Hide Regular Tabs","ctrl+cmd+]"),
        ]),
        ("Desk and Pane", [
            ("renameDesk","Rename Desk","ctrl+cmd+r"),
            ("deleteDesk","Delete Desk","alt+cmd+w"),
            ("renameTab","Rename Tab","shift+cmd+r"),
            ("tabStatus","Set Tab Status…","shift+cmd+i"),
            ("sendNotice","Send notification…","ctrl+cmd+i"),
            ("previousPane","Focus Previous Pane","alt+shift+cmd+p"),
            ("paneLeft","Focus Pane to the Left","ctrl+cmd+left"),
            ("paneRight","Focus Pane to the Right","ctrl+cmd+right"),
            ("paneUp","Focus Pane Above","ctrl+cmd+up"),
            ("paneDown","Focus Pane Below","ctrl+cmd+down"),
            ("toggleFullScreen","Toggle Full Screen","ctrl+cmd+f"),
        ]),
        ("File Actions", [
            ("toggleEditing","Edit or Finish Editing","ctrl+cmd+e"),
            ("openExternal","Open in External App","alt+cmd+o"),
            ("chooseExternal","Open With…","alt+shift+cmd+o"),
        ]),
        ("Window and Help", [
            ("findNext","Find Next","cmd+g"),
            ("findPrevious","Find Previous","shift+cmd+g"),
            ("closeWindow","Close Window",""),
            ("windowZoom","Zoom",""),
            ("bringAllToFront","Bring All to Front",""),
            ("hideOthers","Hide Others","alt+cmd+h"),
            ("showAll","Show All",""),
            ("userGuide","Nomoo User Guide","shift+cmd+/"),
            ("openConfigFolder","Open Configuration Folder",""),
            ("copyDiagnostics","Copy Diagnostics",""),
            ("about","About Nomoo",""),
            ("manualUpdate","Check for Updates…",""),
            ("projectPage","Project Website",""),
            ("feedback","Send Feedback…",""),
        ]),
    ]

    // Keep the original IDs so existing settings and CLI bindings continue to work.
    static let sidebarKeys = (1...9).map { "desk\($0)" }
    private static let switching: [Group] = [
        ("Sidebar Navigation", sidebarKeys.enumerated().map { index, id in
            (id, "Sidebar Target \(index + 1)", "cmd+\(index + 1)")
        }),
        ("Switch Workspace", [
            ("workspace1","Workspace 1","ctrl+cmd+1"),
            ("workspace2","Workspace 2","ctrl+cmd+2"),
            ("workspace3","Workspace 3","ctrl+cmd+3"),
            ("workspace4","Workspace 4","ctrl+cmd+4"),
            ("workspace5","Workspace 5","ctrl+cmd+5"),
            ("workspace6","Workspace 6","ctrl+cmd+6"),
            ("workspace7","Workspace 7","ctrl+cmd+7"),
            ("workspace8","Workspace 8","ctrl+cmd+8"),
            ("workspace9","Workspace 9","ctrl+cmd+9"),
        ]),
    ]

    static let numberedIDs = Set(switching.flatMap { $0.1.map { $0.0 } })

    private static let activity: [Action] = [
        ("activitySearch","Search Activity","cmd+f"),
        ("activityUnreadOnly","Unread only","cmd+u"),
        ("activityMarkRead","Mark as read","cmd+r"),
        ("activityReadAll","Mark all as read","shift+cmd+r"),
        ("activityEditStatus","Edit status","cmd+i"),
        ("activityRemove","Remove Notification or Clear Status","cmd+backspace"),
        ("activityClearRead","Clear read","shift+cmd+backspace"),
    ]
    static let activityIDs = Set(activity.map { $0.0 })
    static let activitySharedIDs: Set<String> = ["closeFocusedItem","terminate","showActivity","jumpToUnread"]
    static let documentIDs: Set<String> = ["find","panelLine","save","preview","outline","toggleEditing","openExternal","chooseExternal"]

    static let groups: [Group] = standard + additional + [("Activity", activity)] + switching
    // Preserve CLI listing order independently of Settings page order.
    static let actions = (standard + switching + additional).flatMap { $0.1 } + activity
    static let defaults = Dictionary(uniqueKeysWithValues: actions.map { ($0.0,$0.2) })
    static let titles = Dictionary(uniqueKeysWithValues: actions.map { ($0.0,$0.1) })

    static func nativeKey(_ raw: String, id: String?) -> String? {
        let value = raw.trimmingCharacters(in:.whitespaces).lowercased()
        if value.isEmpty || (id == "quickFile" && value == "double-shift") { return value }
        guard let key = EditorPreferences.shortcut(value), !key.contains(" "),
              !key.contains("numpad"), key != "shift+enter" else { return nil }
        return key
    }

    // Both actions conventionally use ⇧⌘G, in mutually exclusive contexts.
    static func shareContextKey(_ lhs: String, _ rhs: String) -> Bool {
        (lhs == "filesFolder" && rhs == "findPrevious") || (lhs == "findPrevious" && rhs == "filesFolder")
    }

    static func validated(_ input:[String:String], editorStrokes: Set<String> = []) throws -> [String:String] {
        var result = defaults
        for (id,raw) in input {
            guard defaults[id] != nil, let key = nativeKey(raw,id:id) else { throw CocoaError(.fileReadCorruptFile) }
            result[id] = key
        }
        // A previously assigned key wins over a newly introduced default.
        for id in expandedIDs where input[id] == nil {
            guard let key = result[id], !key.isEmpty else { continue }
            if (!filePanelIDs.contains(id) && editorStrokes.contains(key)) || result.contains(where: { other, value in
                other != id && value == key && !activityIDs.contains(other) && !shareContextKey(other, id)
            }) { result[id] = "" }
        }
        let keys = result.compactMap { id, key -> String? in
            if id == "filesFolder", key == result["findPrevious"] { return nil }
            return !activityIDs.contains(id) && !key.isEmpty ? key : nil
        }
        // Panel-local actions can share a stroke with a workspace action, but
        // must not hide window close, quit or activity navigation.
        let shared = Set(activitySharedIDs.compactMap { result[$0] })
        for id in activityIDs where input[id] == nil && shared.contains(result[id] ?? "") { result[id] = "" }
        let local = activityIDs.compactMap { result[$0] }.filter { !$0.isEmpty }
        guard Set(local).count == local.count,
              !local.contains(where: { systemKeys.contains($0) || shared.contains($0) })
        else { throw CocoaError(.fileReadCorruptFile) }
        guard Set(keys).count == keys.count, systemKeys.isDisjoint(with:keys),
              !(result["zoomIn"] == "cmd+=" && keys.contains("shift+cmd+=")) else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    // Older versions wrote a complete defaults dictionary, including empty placeholders.
    // Never fill an explicit unbinding in a current or partial settings file.
    static func upgrading(_ saved: [String:String], editorFile: URL) throws -> [String:String] {
        var input = saved
        if saved["commands"] == nil, saved["desk9"] != nil, saved["workspace9"] != nil {
            for id in formerlyEmpty where saved[id] == "" { input.removeValue(forKey:id) }
        }
        var keys = try validated(input)
        let newActions = expandedIDs.filter { input[$0] == nil }
        if !newActions.isEmpty, let editor = try? EditorPreferences.load(editorFile,keys:[:]) {
            let occupied = Set(editor.bindings.filter { $0["command"]?.hasPrefix("-") != true }
                .flatMap { ($0["key"] ?? "").split(separator:" ").map(String.init) })
            for id in newActions where occupied.contains(keys[id] ?? "") { keys[id] = "" }
        }
        return keys
    }

    static let formerlyEmpty: Set<String> = ["reloadSettings","renameWorkspace","showHistory","closeWorkspace","editTab"]
    static let expandedIDs = Set(additional.flatMap { $0.1 }.map { $0.0 }).union(formerlyEmpty).union(["showActivity"])

    static let systemKeys: Set<String> = ["cmd+h","cmd+m"]

    // Keep the owner because Copy can pass through to Monaco on the second
    // stroke of ⌘K ⌘C. Another action assigned to ⌘C would intercept it.
    static func reserved(_ values:[String:String]) -> [String:String] {
        var keys = [String:String]()
        for (id,key) in values where !activityIDs.contains(id) && !filePanelIDs.contains(id) && !key.isEmpty {
            keys[key] = id
            if id == "zoomIn", key == "cmd+=" { keys["shift+cmd+="] = id }
        }
        return keys
    }

    static func conflicts(_ key:String, with reserved:[String:String]) -> Bool {
        key.split(separator:" ").contains { part in
            guard let owner = reserved[String(part)] else { return false }
            return !(key == "cmd+k cmd+c" && part == "cmd+c" && owner == "copy")
        }
    }

    static func assigning(_ raw: String, to id: String, keys: [String:String],
                          editor: EditorPreferences) -> [String:String]? {
        var next = keys
        next[id] = raw
        guard let valid = try? validated(next) else { return nil }
        let reservedKeys = reserved(valid)
        guard !editor.bindings.contains(where: {
            $0["command"]?.hasPrefix("-") != true && conflicts($0["key"] ?? "", with:reservedKeys)
        }) else { return nil }
        return valid
    }
}

// Local editor options, shortcuts and trusted formatter commands.
struct EditorPreferences {
    typealias Object = [String: Any]
    var settings: Object = [:]
    let invalidSetting: String?
    var bindings: [[String: String]] = []
    var skipped = 0
    var reservedKeys: [String:String]
    private(set) var formatterCommands = [String]()
    private(set) var formatters = OpenCommands()
    var object: Object { ["settings": settings, "keybindings": bindings, "formatterCommands":formatterCommands] }

    mutating func setFormatters(_ lines: [String]) throws {
        let rules = try OpenCommands(lines.joined(separator:"\n"),appendTarget:false)
        formatterCommands = lines
        formatters = rules
    }

    static func load(_ file: URL, keys:[String:String] = NomooShortcuts.defaults) throws -> Self {
        guard FileManager.default.fileExists(atPath: file.path) else { return Self(keys:keys) }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? .max) <= 2_097_152 else {
            throw CocoaError(.fileReadTooLarge)
        }
        return try load(Data(contentsOf:file), keys:keys)
    }

    static func load(_ data: Data, keys:[String:String] = NomooShortcuts.defaults) throws -> Self {
        guard data.count <= 2_097_152 else { throw CocoaError(.fileReadTooLarge) }
        guard let raw = try JSONSerialization.jsonObject(with:data, options:[.json5Allowed]) as? Object,
              let options = (raw["settings"] ?? Object()) as? Object,
              let rules = (raw["keybindings"] ?? [Object]()) as? [Object] else { throw CocoaError(.fileReadCorruptFile) }
        guard let lines = (raw["formatterCommands"] ?? [String]()) as? [String] else { throw CocoaError(.fileReadCorruptFile) }
        var value = Self(options, rules, keys:keys)
        try value.setFormatters(lines)
        return value
    }

    static let defaults: Object = [
        "editor.tabSize": 4, "editor.insertSpaces": true, "editor.detectIndentation": true,
        "editor.folding": true, "editor.smoothScrolling": false, "editor.scrollBeyondLastLine": false,
        "editor.dragAndDrop": true, "editor.copyWithSyntaxHighlighting": true,
        "editor.autoClosingBrackets": "languageDefined", "editor.autoClosingQuotes": "languageDefined",
        "editor.lineNumbers": "on", "editor.renderWhitespace": "selection"
    ]

    mutating func assign(_ text: String, to command: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.commands.contains(command) else { return false }
        if value.isEmpty {
            bindings.removeAll { $0["command"] == command }
            return true
        }
        guard let key = Self.shortcut(value), !Self.systemConflict(key),
              !NomooShortcuts.conflicts(key,with:reservedKeys),
              !bindings.contains(where: { $0["command"] != command && Self.conflicts(key,with:$0) }) else { return false }
        bindings.removeAll { $0["command"] == command }
        bindings.append(["key":key, "command":command, "when":""])
        return true
    }

    init(_ options: Object = [:], _ rules: [Object] = [], keys:[String:String] = NomooShortcuts.defaults) {
        reservedKeys = NomooShortcuts.reserved(keys)
        let accepted = Self.filter(options)
        // Validate before merging defaults. NSNumber compares true to 1 and false to 0.
        invalidSetting = options.keys.sorted().first { key in
            guard let original = options[key], let value = accepted[key] else { return true }
            return !(original as AnyObject).isEqual(value)
        }
        settings = Self.defaults.merging(accepted) { _, value in value }
        for rule in rules {
            guard let command = rule["command"] as? String else { skipped += 1; continue }
            guard Self.commands.contains(command.hasPrefix("-") ? String(command.dropFirst()) : command),
                  rule.keys.allSatisfy({ ["key", "command", "when"].contains($0) }),
                  let key = rule["key"] as? String,
                  let shortcut = Self.shortcut(key),
                  command.hasPrefix("-") || (!Self.systemConflict(shortcut) && !NomooShortcuts.conflicts(shortcut,with:reservedKeys)),
                  let expression = (rule["when"] ?? "") as? String,
                  let condition = Self.context(expression)
            else { skipped += 1; continue }
            let binding = ["key": shortcut, "command": command, "when": condition]
            if command.hasPrefix("-") {
                bindings.removeAll { $0["key"] == shortcut && $0["command"] == String(command.dropFirst())
                    && (condition.isEmpty || $0["when"] == condition) }
            }
            bindings.append(binding)
        }
        // Keep the last occurrence of a duplicate, then check the effective
        // rules after removals. Distinct Monaco contexts can reuse a key.
        var seen = Set<[String:String]>()
        bindings = bindings.reversed().filter { seen.insert($0).inserted }.reversed()
        var used = Set<String>()
        var prefixes = Set<String>()
        for binding in bindings where binding["command"]?.hasPrefix("-") == false {
            guard let key = binding["key"], let condition = binding["when"] else { continue }
            let context = condition + "\n"
            if !used.insert(context + key).inserted || prefixes.contains(context + key) {
                skipped += 1
            } else if let space = key.firstIndex(of: " ") {
                let prefix = context + key[..<space]
                if used.contains(prefix) { skipped += 1 }
                prefixes.insert(prefix)
            }
        }
    }

    // Preserve supported predicates. Dropping an unknown guard would broaden a shortcut.
    private static func context(_ expression: String) -> String? {
        if expression.isEmpty { return "" }
        var terms = [String]()
        for part in expression.components(separatedBy: "&&") {
            let term = part.trimmingCharacters(in: .whitespaces)
            let name = term.hasPrefix("!") ? String(term.dropFirst()) : term
            guard ["editorTextFocus","editorFocus","textInputFocus","editorReadonly","editorHasSelection",
                   "editorHasMultipleSelections","findWidgetVisible","inSnippetMode","notebookEditorFocused",
                   "inlineSuggestionVisible","foldingEnabled","editorHasRenameProvider","suggestWidgetVisible"].contains(name)
                || term.range(of: #"^editorLangId\s*(?:==|!=)\s*[\w+-]+$"#, options: .regularExpression) != nil else { return nil }
            terms.append(term)
        }
        return terms.joined(separator: " && ")
    }

    private static func filter(_ source: Object, language: Bool = false) -> Object {
        var out = Object()
        for (name, value) in source {
            switch name {
            case "editor.tabSize":
                if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let n = value as? Int, (1...16).contains(n) { out[name] = n }
            case "editor.lineNumbers":
                if let s = value as? String, ["on","off","relative","interval"].contains(s) { out[name] = s }
            case "editor.renderWhitespace":
                if let s = value as? String, ["none","selection","boundary","all"].contains(s) { out[name] = s }
            case "editor.wordWrap":
                if let s = value as? String, ["on","off","bounded","wordWrapColumn"].contains(s) { out[name] = s }
            case "editor.wordWrapColumn":
                if let n = value as? Int, (10...1000).contains(n) { out[name] = n }
            case "editor.insertSpaces", "editor.detectIndentation", "editor.smoothScrolling",
                 "editor.scrollBeyondLastLine", "editor.folding",
                 "editor.dragAndDrop", "editor.useTabStops", "editor.comments.insertSpace",
                 "editor.comments.ignoreEmptyLines", "editor.copyWithSyntaxHighlighting":
                if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { out[name] = n.boolValue }
            case "editor.autoClosingBrackets", "editor.autoClosingQuotes":
                if let s = value as? String, ["always","languageDefined","beforeWhitespace","never"].contains(s) { out[name] = s }
            case "editor.multiCursorModifier":
                if let s = value as? String, ["alt","ctrlCmd"].contains(s) { out[name] = s }
            default:
                if !language, name.range(of: #"^(\[[\w+-]+\])+$"#, options: .regularExpression) != nil,
                   let values = value as? Object {
                    let sub = filter(values, language: true)
                    if !sub.isEmpty { out[name] = sub }
                }
            }
        }
        return out
    }

    static let editorGroups: [(String,[(String,String)])] = [
        ("Editor · Lines",[
            ("editor.action.copyLinesDownAction","Duplicate line"),
            ("editor.action.copyLinesUpAction","Copy line up"),
            ("editor.action.duplicateSelection","Duplicate selection"),
            ("editor.action.deleteLines","Delete line"),
            ("editor.action.moveLinesUpAction","Move line up"),
            ("editor.action.moveLinesDownAction","Move line down"),
            ("editor.action.insertLineAfter","Insert line below"),
            ("editor.action.insertLineBefore","Insert line above"),
            ("editor.action.joinLines","Join lines"),
            ("lineBreakInsert","Insert line break"),
        ]),
        ("Editor · Search and selection",[
            ("editor.action.gotoLine","Go to line"),
            ("editor.action.startFindReplaceAction","Find and replace"),
            ("editor.action.nextMatchFindAction","Next match"),
            ("editor.action.previousMatchFindAction","Previous match"),
            ("editor.action.addSelectionToNextFindMatch","Select next occurrence"),
            ("editor.action.selectHighlights","Select all matches"),
            ("editor.action.changeAll","Change all occurrences"),
            ("editor.action.toggleColumnSelection","Column selection"),
            ("editor.action.smartSelect.grow","Expand selection"),
            ("editor.action.smartSelect.shrink","Shrink selection"),
            ("editor.action.jumpToBracket","Jump to bracket"),
        ]),
        ("Editor · Text",[
            ("editor.action.commentLine","Toggle line comment"),
            ("editor.action.blockComment","Toggle block comment"),
            ("editor.action.indentLines","Indent lines"),
            ("editor.action.outdentLines","Outdent lines"),
            ("editor.action.transformToUppercase","Uppercase"),
            ("editor.action.transformToLowercase","Lowercase"),
            ("editor.action.sortLinesAscending","Sort lines ascending"),
            ("editor.action.sortLinesDescending","Sort lines descending"),
            ("editor.action.trimTrailingWhitespace","Trim trailing whitespace"),
        ]),
        ("Editor · Folding",[
            ("editor.fold","Fold"),
            ("editor.unfold","Unfold"),
            ("editor.foldAll","Fold all"),
            ("editor.unfoldAll","Unfold all"),
            ("editor.foldRecursively","Fold recursively"),
            ("editor.unfoldRecursively","Unfold recursively"),
            ("editor.toggleFold","Toggle folding"),
        ]),
        ("Editor · Cursor",[
            ("cursorUndo","Undo cursor move"),
            ("cursorTop","Beginning of document"),
            ("cursorBottom","End of document"),
            ("cursorHome","Beginning of line"),
            ("cursorEnd","End of line"),
            ("cursorLeft","Move left"),
            ("cursorRight","Move right"),
            ("cursorUp","Move up"),
            ("cursorDown","Move down"),
            ("editor.action.insertCursorAbove","Add cursor above"),
            ("editor.action.insertCursorBelow","Add cursor below"),
        ]),
        ("Editor · Words",[
            ("cursorWordLeft","Previous word"),
            ("cursorWordRight","Next word"),
            ("cursorWordLeftSelect","Select word left"),
            ("cursorWordRightSelect","Select word right"),
            ("cursorWordPartLeft","Previous word part"),
            ("cursorWordPartRight","Next word part"),
            ("cursorWordPartLeftSelect","Select word part left"),
            ("cursorWordPartRightSelect","Select word part right"),
            ("deleteWordLeft","Delete word left"),
            ("deleteWordRight","Delete word right"),
            ("deleteWordPartLeft","Delete word part left"),
            ("deleteWordPartRight","Delete word part right"),
        ]),
        // Native Edit menu bindings and additional Monaco shortcuts are
        // distinct even where the two commands have the same ID.
        ("Editor · Common", [
            ("actions.find","Find"), ("editor.action.clipboardCutAction","Cut"),
            ("editor.action.selectAll","Select All"), ("undo","Undo"), ("redo","Redo")
        ])
    ]
    static let commandTitles = Dictionary(uniqueKeysWithValues: editorGroups.flatMap { $0.1 })
    static let commands = Set(commandTitles.keys)

    static func systemConflict(_ key:String) -> Bool {
        key.split(separator:" ").contains { NomooShortcuts.systemKeys.contains(String($0)) }
    }

    // Two chords can share the same prefix. A single stroke bound to that
    // prefix would make either the single action or the chord unreachable.
    static func conflicts(_ key:String, with binding:[String:String]) -> Bool {
        guard let other = binding["key"], binding["command"]?.hasPrefix("-") != true else { return false }
        return key == other || key.hasPrefix(other + " ") || other.hasPrefix(key + " ")
    }

    static func shortcut(_ input: String) -> String? {
        let parts = input.lowercased().split(separator: " ")
        guard (1...2).contains(parts.count) else { return nil }
        var result = [String]()
        for part in parts {
            var tokens = part.components(separatedBy: "+")
            let key = tokens.removeLast()
            let modifiers = ["ctrl","alt","shift","cmd"].filter(tokens.contains)
            guard tokens.count == modifiers.count,
                  key.range(of: #"^([a-z0-9]|f[1-9]|f1[0-9]|numpad_(?:add|subtract|divide)|tab|enter|space|backspace|delete|up|down|left|right|home|end|pageup|pagedown|escape|[-=,./;'\\\[\]])$"#, options: .regularExpression) != nil,
                  !result.isEmpty || (key == "enter" && modifiers == ["shift"]) || modifiers.contains(where: { $0 != "shift" }) || key.range(of: #"^f\d+$"#, options: .regularExpression) != nil else { return nil }
            let stroke = (modifiers + [key]).joined(separator: "+")
            result.append(stroke)
        }
        return result.joined(separator: " ")
    }
}

extension EditorPreferences {
    func encoded() throws -> Data {
        try JSONSerialization.data(withJSONObject:object, options:[.prettyPrinted,.sortedKeys])
    }

    func save(_ url: URL) throws {
        let data = try encoded()
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(), withIntermediateDirectories:true)
        try data.write(to: url, options: .atomic)
    }
}

#if canImport(AppKit)
import AppKit

@MainActor
extension NomooShortcuts {
    static var current = defaults {
        didSet {
            lookup = bindings(current, activityOnly:false)
            activityLookup = bindings(current, activityOnly:true)
            NotificationCenter.default.post(name:changed,object:nil)
        }
    }
    static let changed = Notification.Name("NomooShortcutsChanged")
    private static func bindings(_ values: [String:String], activityOnly: Bool) -> [String:String] {
        var result = [String:String]()
        for (id,key) in values where !key.isEmpty && activityIDs.contains(id) == activityOnly {
            if id == "filesFolder", key == values["findPrevious"] { continue }
            result[key] = id
        }
        return result
    }
    private static var lookup = bindings(defaults, activityOnly:false)
    private static var activityLookup = bindings(defaults, activityOnly:true)
    private static let modifiers: [(String,NSEvent.ModifierFlags,String)] = [
        ("ctrl",.control,"⌃"),("alt",.option,"⌥"),("shift",.shift,"⇧"),("cmd",.command,"⌘")]
    private static let special: [String:String] = {
        var values = ["left":"\u{f702}","right":"\u{f703}","up":"\u{f700}","down":"\u{f701}",
                      "backspace":"\u{8}","tab":"\t","enter":"\r","space":" ","escape":"\u{1b}",
                      "delete":"\u{f728}","home":"\u{f729}","end":"\u{f72b}","pageup":"\u{f72c}","pagedown":"\u{f72d}"]
        for i in 1...19 { values["f\(i)"] = String(UnicodeScalar(0xf703+i)!) }
        return values
    }()
    private static func stroke(_ event:NSEvent) -> String? {
        let key: String
        switch event.keyCode {
        case 123: key = "left"
        case 124: key = "right"
        case 125: key = "down"
        case 126: key = "up"
        default:
            guard let raw = event.characters(byApplyingModifiers:[])?.lowercased() else { return nil }
            key = raw == "\u{7f}" ? "backspace" : special.first(where:{$0.value == raw})?.key ?? raw
        }
        let flags = event.modifierFlags
        return modifiers.reduce("") { $0 + (flags.contains($1.1) ? $1.0+"+" : "") } + key
    }
    static func activityAction(_ event: NSEvent) -> String? {
        stroke(event).flatMap { activityLookup[$0] }
    }
    static func action(_ event:NSEvent) -> String? {
        guard let stroke = stroke(event) else { return nil }
        if event.window is NSPanel, stroke == current["filesFolder"] { return "filesFolder" }
        return lookup[stroke] ?? (stroke == "shift+cmd+=" && current["zoomIn"] == "cmd+=" ? "zoomIn" : nil)
    }
    // Use the same action IDs as event routing. Fixed AppKit keys are shown first.
    static func tooltip(_ title: String, _ ids: String..., fixed: [String] = []) -> String {
        var keys = fixed
        for id in ids {
            guard let stroke = current[id], !stroke.isEmpty else { continue }
            let label = display(stroke)
            if !keys.contains(label) { keys.append(label) }
        }
        return keys.isEmpty ? title : title + " (" + keys.joined(separator: " / ") + ")"
    }

    private static let keyLabels = [
        "backspace":"⌫", "delete":"⌦", "enter":"↩", "escape":"Esc", "tab":"⇥", "space":"Space",
        "left":"←", "right":"→", "up":"↑", "down":"↓", "home":"↖", "end":"↘", "pageup":"⇞", "pagedown":"⇟",
        "numpad_add":"Num +", "numpad_subtract":"Num −", "numpad_divide":"Num /"
    ]
    static func display(_ stroke:String) -> String {
        if stroke == "double-shift" { return "⇧ ⇧" }
        if stroke.contains(" ") { return stroke.split(separator:" ").map { display(String($0)) }.joined(separator:" ") }
        return stroke.components(separatedBy:"+").map { part in
            modifiers.first { $0.0 == part }?.2 ?? keyLabels[part] ?? part.uppercased()
        }.joined()
    }
    static func equivalent(_ id:String) -> (String,NSEvent.ModifierFlags) {
        var parts = (current[id] ?? "").components(separatedBy:"+")
        let key = parts.removeLast()
        var flags = NSEvent.ModifierFlags()
        for (name,flag,_) in modifiers where parts.contains(name) { flags.insert(flag) }
        return (special[key] ?? key,flags)
    }
    static func apply(_ id:String,to item:NSMenuItem) {
        if id == "zoomIn", current[id] == "cmd+=" {
            item.keyEquivalent = "+"
            item.keyEquivalentModifierMask = .command
        } else { (item.keyEquivalent,item.keyEquivalentModifierMask) = equivalent(id) }
    }
}
#endif

import Foundation

@main
struct EditorSettingsSmoke {
    static func main() throws {
        let keys = try NomooShortcuts.validated(["splitRight":"cmd+alt+r","desk1":"", "quickFile":"ctrl+cmd+p"])
        precondition(keys["splitRight"] == "alt+cmd+r" && keys["desk1"] == "")
        var remapped = EditorPreferences(keys:keys)
        precondition(remapped.assign("cmd+d",to:"editor.action.deleteLines"))
        precondition(!remapped.assign("cmd+alt+r",to:"editor.action.deleteLines"))
        for bad in [["splitRight":"cmd+t"],["newTab":"x"],["unknown":"cmd+y"]] {
            precondition((try? NomooShortcuts.validated(bad)) == nil)
        }
        let current = try NomooShortcuts.validated(NomooShortcuts.defaults)
        precondition(current["findNext"] == "cmd+g" && current["findPrevious"] == "shift+cmd+g")
        precondition(current["filesFolder"] == current["findPrevious"])
        precondition((try? NomooShortcuts.validated(["newDesk":"shift+cmd+g", "filesFolder":"shift+cmd+g"])) == nil)
        let existingGlobal = try NomooShortcuts.validated(["newDesk":"cmd+g"])
        precondition(existingGlobal["newDesk"] == "cmd+g" && existingGlobal["findNext"] == "")
        let existingEditor = try NomooShortcuts.validated([:], editorStrokes: ["cmd+g", "shift+cmd+g"])
        precondition(existingEditor["findNext"] == "" && existingEditor["findPrevious"] == "" &&
                     existingEditor["filesFolder"] == "shift+cmd+g")
        precondition(current["activitySearch"] == current["find"])
        precondition(current["activityEditStatus"] == current["editTab"])
        precondition((try? NomooShortcuts.validated(["activityReadAll":"cmd+r"])) == nil)
        precondition((try? NomooShortcuts.validated(["activityRemove":"cmd+w"])) == nil)
        let customClose = try NomooShortcuts.validated(["closeFocusedItem":"cmd+r"])
        precondition(customClose["closeFocusedItem"] == "cmd+r" && customClose["activityMarkRead"] == "")
        var chords = EditorPreferences()
        let comment = "editor.action.commentLine", delete = "editor.action.deleteLines"
        precondition(chords.assign("cmd+k cmd+c",to:comment))
        precondition(!chords.assign("cmd+k",to:delete))
        precondition(chords.assign("cmd+k cmd+y",to:delete))
        precondition(chords.assign("cmd+y",to:delete))
        precondition(!chords.assign("cmd+y cmd+k",to:comment))
        precondition(NomooShortcuts.assigning("cmd+k",to:"activitySearch",keys:current,editor:chords) != nil)
        let single = ["key":"cmd+k", "command":delete]
        let pair = ["key":"cmd+k cmd+c", "command":comment]
        let remove = ["key":"cmd+k", "command":"-" + delete]
        precondition(EditorPreferences([:], [pair, single]).skipped == 1)
        precondition(EditorPreferences([:], [single, pair]).skipped == 1)
        precondition(EditorPreferences([:], [single, remove, pair]).skipped == 0)
        precondition(EditorPreferences([:], [single, single]).bindings.count == 1)
        let conditional = [["key":"cmd+k","command":comment,"when":"editorHasSelection"],
                           ["key":"cmd+k","command":delete,"when":"!editorHasSelection"]]
        precondition(EditorPreferences([:], conditional).skipped == 0)
        let noCopy = try NomooShortcuts.validated(["copy":""])
        precondition(NomooShortcuts.assigning("cmd+c",to:"splitRight",keys:noCopy,editor:chords) == nil)
        let rebound = try NomooShortcuts.validated(["zoomIn":"", "splitRight":"cmd+="])
        var zoom = EditorPreferences(keys:rebound)
        precondition(zoom.assign("shift+cmd+=",to:delete))
        precondition(NomooShortcuts.assigning("cmd+=",to:"zoomIn",keys:current,editor:zoom) == nil)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        func write(_ file: String, _ json: String) throws -> URL {
            let url = dir.appendingPathComponent(file)
            try Data(json.utf8).write(to: url)
            return url
        }
        let existing = try write("monaco.jsonc", """
        {"keybindings":[{"key":"cmd+p","command":"editor.action.deleteLines"}]}
        """)
        var old = NomooShortcuts.defaults.filter { !NomooShortcuts.expandedIDs.contains($0.key) }
        for id in NomooShortcuts.formerlyEmpty { old[id] = "" }
        old["newDesk"] = "shift+cmd+p"
        let migrated = try NomooShortcuts.upgrading(old, editorFile:existing)
        precondition(migrated["commands"] == "" && migrated["quickFileKey"] == "")
        precondition(migrated["newDesk"] == "shift+cmd+p" && migrated["showHistory"] == "shift+cmd+h")
        let unbound = try NomooShortcuts.upgrading(["showHistory":""], editorFile:existing)
        precondition(unbound["showHistory"] == "")
        let file = try write("monaco.jsonc", """
        {
          // Nomoo editor
          "settings":{"editor.fontSize":45,"editor.wordWrap":"on","editor.lineNumbers":"relative",
            "[swift]":{"editor.tabSize":2,"editor.fontFamily":"Test"}},
          "formatterCommands":["go = gofmt","ts,js = prettier --stdin-filepath {target}"],
          "keybindings":[
            {"key":"cmd+w","command":"editor.action.deleteLines"},
            {"key":"cmd+k cmd+c","command":"editor.action.commentLine"},
          ],
        }
        """)
        var prefs = try EditorPreferences.load(file)
        let script = dir.appendingPathComponent("a b.ts")
        precondition(prefs.formatters.arguments(for:script,line:nil) == ["prettier","--stdin-filepath",script.path])
        precondition(prefs.formatters.arguments(for:dir.appendingPathComponent("a.go"),line:nil) == ["gofmt"])
        precondition(!prefs.assign("cmd+alt+l",to:"editor.action.deleteLines"))
        do {
            try prefs.setFormatters(["ts = prettier","ts = duplicate"])
            preconditionFailure("Duplicate extension accepted")
        } catch OpenCommands.Invalid.rule(2) {}
        precondition(prefs.settings["editor.fontSize"] == nil && (prefs.settings["[swift]"] as? [String:Int]) == ["editor.tabSize":2])
        precondition(prefs.settings["editor.lineNumbers"] as? String == "relative")
        precondition(prefs.bindings.count == 1 && prefs.skipped == 1)
        precondition(prefs.assign("ctrl+alt+d",to:"editor.action.copyLinesDownAction"))
        precondition(!prefs.assign("alt+ctrl+d",to:"editor.action.deleteLines"))
        precondition(!prefs.assign("cmd+d",to:"editor.action.deleteLines"))
        precondition(!prefs.assign("q",to:"editor.action.deleteLines"))
        try prefs.save(file)
        let decoded = try EditorPreferences.load(prefs.encoded())
        precondition(NSDictionary(dictionary:prefs.object).isEqual(to:decoded.object))
        var restored = try EditorPreferences.load(file)
        precondition(NSDictionary(dictionary:prefs.object).isEqual(to:restored.object))
        precondition(restored.assign("",to:"editor.action.copyLinesDownAction") && restored.bindings.count == 1)
        // A snapshot written by an older build must not override app shortcuts.
        let conflicts = ["cmd+d","cmd+shift+d","cmd+-","cmd+=","shift+cmd+=","cmd+0",
                         "cmd+e","cmd+alt+left","cmd+alt+right","cmd+shift+backspace",
                         "cmd+w","cmd+b","cmd+1","cmd+ctrl+9","cmd+shift+]",
                         "cmd+d cmd+i","cmd+k cmd+d","cmd+alt+p"]
        let rules = conflicts.map { ["key":$0,"command":"editor.action.deleteLines"] }
        let legacy: EditorPreferences.Object = ["settings":[:],"keybindings":rules]
        try JSONSerialization.data(withJSONObject:legacy).write(to:file)
        let filtered = try EditorPreferences.load(file)
        precondition(filtered.bindings.isEmpty && filtered.skipped == conflicts.count)
        precondition(EditorPreferences([:],rules).bindings.isEmpty)
        print("PASS JSONC, overrides, reserved keys, context, appearance, persistence")
    }
}

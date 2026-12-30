import Foundation

/// Edits the same app bindings and Monaco overrides used by Settings.
/// Built-in Monaco commands without overrides deliberately have no reported key.
@MainActor
struct KeybindingControl {
    private struct Action {
        let id: String
        let scope: String
        let title: String
        let defaultKey: String?
    }

    private static let actions = NomooShortcuts.actions.map { id, title, key in
        let scope = NomooShortcuts.activityIDs.contains(id) ? "activity" : id.hasPrefix("nomoo.") ? "editor" : "app"
        return Action(id:id, scope:scope, title:title, defaultKey:key)
    } + EditorPreferences.commands.sorted().map { Action(id:$0, scope:"editor", title:EditorPreferences.commandTitles[$0] ?? $0, defaultKey:nil) }

    var keys: [String:String]
    var editor: EditorPreferences

    private func row(_ action:Action) -> [String:Any] {
        let overrides = action.defaultKey == nil ? editor.bindings.filter { $0["command"] == action.id } : []
        let key = action.defaultKey == nil ? overrides.last?["key"] ?? "" : keys[action.id] ?? ""
        var item: [String:Any] = [
            "id":action.id, "title":localized(action.title), "scope":action.scope,
            "key":key, "display":NomooShortcuts.display(key), "modified":key != (action.defaultKey ?? "")
        ]
        if let value = action.defaultKey { item["defaultKey"] = value }
        else { item["overrides"] = overrides }
        return item
    }

    private func conflicts(_ key:String, _ scope:String?, _ target:Action?) -> [[String:Any]] {
        let appKey = target?.defaultKey != nil || (target == nil && scope != "editor" && !key.contains(" "))
        let candidate = NomooShortcuts.reserved([target?.id ?? "":key])
        return Self.actions.compactMap { entry in
            if let target, entry.id == target.id, entry.scope == target.scope { return nil }
            if let target, NomooShortcuts.shareContextKey(entry.id, target.id) { return nil }
            if scope == "activity" {
                guard entry.scope == "activity" || NomooShortcuts.activitySharedIDs.contains(entry.id) else { return nil }
                guard keys[entry.id] == key else { return nil }
            } else if entry.scope == "activity" {
                guard scope == nil || NomooShortcuts.activitySharedIDs.contains(target?.id ?? ""),
                      keys[entry.id] == key else { return nil }
            } else if entry.defaultKey == nil {
                guard editor.bindings.contains(where: { binding in
                    guard binding["command"] == entry.id, let stroke = binding["key"] else { return false }
                    return appKey ? NomooShortcuts.conflicts(stroke,with:candidate)
                                  : EditorPreferences.conflicts(key,with:binding)
                }) else { return nil }
            } else {
                guard let assigned = keys[entry.id], !assigned.isEmpty else { return nil }
                guard candidate[assigned] != nil ||
                    NomooShortcuts.conflicts(key,with:NomooShortcuts.reserved([entry.id:assigned])) else { return nil }
            }
            return row(entry)
        }
    }

    func perform(_ request: KeybindingRequest, saveKeys: ([String:String]) throws -> Void,
                 saveEditor: (EditorPreferences) throws -> Void) -> AutomationReply {
        func failure(_ code:String, _ message:String) -> AutomationReply {
            var reply = AutomationReply(success:false,message:message)
            reply.code = code
            return reply
        }
        do {
            try request.validate()
            let actions = Self.actions.filter { request.scope == nil || $0.scope == request.scope }
            let target = actions.first { $0.id == request.id }
            if request.id != nil && target == nil {
                return failure("INVALID_ARGUMENT","Unknown shortcut ID or scope. Run nomoo keybinding list.")
            }
            var result: Any
            if request.action == "list" {
                result = actions.map(row)
            } else if request.action == "get", let target {
                result = row(target)
            } else {
                let raw = (request.key ?? target?.defaultKey ?? "").trimmingCharacters(in:.whitespaces).lowercased()
                let scope = target?.scope ?? request.scope
                let key: String
                if raw.isEmpty { key = "" }
                else if raw == "double-shift", target == nil && (scope == nil || scope == "app") {
                    key = raw
                } else if target?.defaultKey == nil, scope == "editor" || scope == nil,
                          let valid = EditorPreferences.shortcut(raw) {
                    key = valid
                } else if let valid = NomooShortcuts.nativeKey(raw,id:target?.id) {
                    key = valid
                } else { return failure("INVALID_ARGUMENT","Invalid shortcut for this scope.") }

                let occupied = request.action == "check" ? conflicts(key,scope,target) : []
                var next = self
                let valid: Bool
                if let target {
                    if target.defaultKey == nil {
                        valid = next.editor.assign(key,to:target.id)
                    } else if let updated = NomooShortcuts.assigning(key,to:target.id,keys:keys,editor:editor) {
                        next.keys = updated
                        valid = true
                    } else { valid = false }
                } else {
                    valid = occupied.isEmpty && !EditorPreferences.systemConflict(key)
                }
                if request.action == "check" {
                    var check: [String:Any] = ["key":key, "available":valid, "conflicts":occupied]
                    if !valid { check["reason"] = occupied.isEmpty ? "Reserved" : "In use" }
                    result = check
                } else if let target {
                    guard valid else { return failure("CONFLICT","Shortcut is reserved or already in use.") }
                    if next.keys != keys { try saveKeys(next.keys) }
                    if next.editor.bindings != editor.bindings { try saveEditor(next.editor) }
                    result = next.row(target)
                } else { return failure("INVALID_ARGUMENT","Missing shortcut ID.") }
            }
            var reply = AutomationReply(success:true)
            reply.payload = try JSONSerialization.data(withJSONObject:result)
            return reply
        } catch let error as AutomationError { return failure("INVALID_ARGUMENT",error.localizedDescription) }
        catch { return failure("CONFLICT",error.localizedDescription) }
    }
}

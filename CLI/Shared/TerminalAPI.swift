import Foundation

/// A single bounded request. Waiting and backoff belong to the short-lived CLI.
public struct TerminalRequest: Codable, Sendable {
    public static let queries = ["read", "screen", "capture", "selection", "status", "size", "cwd", "process"]
    public static let inputs = ["type", "paste", "key", "submit", "interrupt", "eof"]
    public static let actions = queries + inputs + ["wait", "spawn"]
    public var action: String
    public var tab: String
    public var source, session, instance: String?
    public var expectedSession, foreground, revision: String?
    public var tail: Int?
    public var text, title, cwd, executable, requestID: String?
    public var arguments = [String]()
    public var submit = false

    public init(_ action: String, tab: String = "self") {
        self.action = action
        self.tab = tab
    }

    public func validate() throws {
        let bad = AutomationError("Invalid terminal arguments. See nomoo terminal --help.")
        let launch = action == "spawn"
        let input = Self.inputs.contains(action)
        let read = Self.queries.contains(action)
        guard launch || input || read,
              tab == "self" || CoreKind.tab.decode(tab) != nil,
              tail.map({ ["read","screen","capture"].contains(action) && (1...2000).contains($0) }) ?? true,
              title == nil && cwd == nil && executable == nil || launch,
              arguments.isEmpty || launch || action == "key",
              requestID.map({ !read && $0.utf8.count <= 128 && Self.label($0,limit:128) }) ?? true,
              foreground == nil && revision == nil || input,
              expectedSession.map({ CoreKind.session.decode($0) != nil }) ?? true,
              !submit || ["type","paste"].contains(action)
        else { throw bad }
        if launch {
            guard let cwd, let executable, cwd.hasPrefix("/"), executable.hasPrefix("/"),
                  !cwd.utf8.contains(0), !executable.utf8.contains(0),
                  !arguments.isEmpty, !arguments[0].isEmpty, arguments.count <= 256,
                  arguments.allSatisfy({ !$0.utf8.contains(0) }),
                  title.map({ Self.label($0,limit:200) }) ?? true else { throw bad }
        }
        if ["type","paste"].contains(action) {
            guard let text, !text.isEmpty, text.utf8.count <= 12 * 1024,
                  text.unicodeScalars.allSatisfy({ scalar in
                      if action == "paste" && [9,10,13].contains(scalar.value) { return true }
                      return scalar.value >= 32 && !(127...159).contains(scalar.value)
                  }) else { throw AutomationError("Use type for a single line, paste for multiline text, and key for control keys. Maximum 12 KiB.") }
        } else if text != nil { throw bad }
        if action == "key" {
            guard (1...32).contains(arguments.count), arguments.allSatisfy({ Self.key($0) != nil }) else {
                throw AutomationError("Expected 1–32 named terminal keys. Command shortcuts are not terminal keys.")
            }
        }
    }

    private static func label(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && text.count <= limit &&
            text.rangeOfCharacter(from:.controlCharacters) == nil
    }

    // AppKit virtual key codes, not keyboard events. Never route keys through NSApplication.
    public static func key(_ value: String) -> (code:UInt32, character:UInt32, modifiers:Set<String>)? {
        var parts = value.lowercased().components(separatedBy:"+")
        let key = parts.removeLast()
        let mods = Set(parts)
        guard mods.count == parts.count, mods.isSubset(of:["ctrl","alt","shift"]) else { return nil }
        if let code = namedKeys[key] { return (code, key == "space" ? 32 : 0, mods) }
        let letters = "abcdefghijklmnopqrstuvwxyz"
        let codes: [UInt32] = [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6]
        guard mods.contains("ctrl"), key.utf8.count == 1, let c = key.first, let index = letters.firstIndex(of:c) else { return nil }
        return (codes[letters.distance(from:letters.startIndex,to:index)],UInt32(key.utf8.first!),mods)
    }

    private static let namedKeys: [String:UInt32] = [
        "enter":36, "return":36, "escape":53, "esc":53, "tab":48, "space":49, "backspace":51, "delete":117,
        "left":123, "right":124, "up":126, "down":125, "home":115, "end":119, "pageup":116, "pagedown":121,
        "f1":122, "f2":120, "f3":99, "f4":118, "f5":96, "f6":97,
        "f7":98, "f8":100, "f9":101, "f10":109, "f11":103, "f12":111
    ]
}

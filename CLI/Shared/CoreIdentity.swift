import Foundation

public enum CoreKind: String, Codable, CaseIterable, Sendable {
    case instance, window, workspace, desk, split, pane, tab, session

    public var prefix: String {
        switch self {
        case .instance: return "app_"
        case .window: return "win_"
        case .workspace: return "ws_"
        case .session: return "ses_"
        default: return rawValue + "_"
        }
    }

    public func id(_ uuid: UUID) -> String { prefix + Self.encode(uuid) }

    static func encode(_ uuid: UUID) -> String {
        var bytes = uuid.uuid
        let encoded = withUnsafeBytes(of: &bytes) { Data($0).base64EncodedString() }
        return encoded.dropLast(2).replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }

    public func decode(_ value: String) -> UUID? {
        if let legacy = UUID(uuidString: value) { return legacy }
        guard value.hasPrefix(prefix), value.utf8.count == prefix.count + 22 else { return nil }
        let encoded = value.dropFirst(prefix.count).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard let bytes = Data(base64Encoded: encoded + "=="), bytes.count == 16 else { return nil }
        let uuid = UUID(uuid: bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
        return id(uuid) == value ? uuid : nil
    }
}

public struct TerminalContext: Sendable {
    public static let instance = UUID()
    let window, workspace, desk, pane, tab: UUID
    let session = UUID()
    var rootDirectory: URL?

    public static func clearInheritedEnvironment() {
        let env = ProcessInfo.processInfo.environment
        if let cli = env["NOMOO_CLI_PATH"], cli.hasSuffix(".app/Contents/Helpers/nomoo"),
           let path = env["PATH"] {
            let helpers = (cli as NSString).deletingLastPathComponent
            let entries = path.components(separatedBy: ":").filter { $0 != helpers }
            setenv("PATH", entries.joined(separator: ":"), 1)
        }
        for key in ["PROFILE", "SOCKET_PATH", "CLI_PATH", "INSTANCE_ID", "WINDOW_ID", "WORKSPACE_ID",
                    "DESK_ID", "LAYOUT_PANE_ID", "PANE_ID", "TAB_ID", "SESSION_ID", "WORKSPACE_ROOT",
                    "LAUNCH_DIRECTORY", "ORIGINAL_ZDOTDIR"] {
            unsetenv("NOMOO_" + key)
        }
    }

    var environment: [String: String] {
        var values = ["NOMOO_PROFILE": NomooProfile.current.rawValue,
         "NOMOO_INSTANCE_ID": CoreKind.instance.id(Self.instance),
         "NOMOO_WINDOW_ID": CoreKind.window.id(window),
         "NOMOO_WORKSPACE_ID": CoreKind.workspace.id(workspace),
         "NOMOO_DESK_ID": CoreKind.desk.id(desk),
         "NOMOO_LAYOUT_PANE_ID": CoreKind.pane.id(pane),
         "NOMOO_TAB_ID": CoreKind.tab.id(tab),
         "NOMOO_SESSION_ID": CoreKind.session.id(session)]
        values["NOMOO_WORKSPACE_ROOT"] = rootDirectory?.path
        return values
    }
}

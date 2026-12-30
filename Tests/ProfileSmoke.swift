import Foundation

// Resolve production paths without opening any user files or sockets.
@main
enum ProfileSmoke {
    static func main() throws {
        let dev = NomooProfile(bundleIdentifier: "dev.nomoo.preview")
        let release = NomooProfile(bundleIdentifier: "dev.nomoo.app")
        precondition(dev == .development && release == .release)
        precondition(NomooProfile(bundleIdentifier: nil) == dev)
        precondition(NomooProfile(bundleIdentifier: "dev.nomoo.tests.workspace") == dev)
        precondition(dev.configDirectory.path.hasSuffix("/.config/nomoo-dev"))
        precondition(release.configDirectory.path.hasSuffix("/.config/nomoo"))
        precondition(dev.workspaceFile.path.hasSuffix("/Application Support/Nomoo Dev/workspaces.json"))
        precondition(release.workspaceFile.path.hasSuffix("/Application Support/Nomoo/workspaces.json"))

        for (profile, other) in [(dev, release), (release, dev)] {
            let primary = try AutomationSocket.clientPath(profile: profile, environment: [:])
            let listener = try AutomationSocket.defaultPath(for: profile)
            precondition(primary == listener)
            precondition(primary.hasSuffix(profile == dev ? "/nomoo-dev/app.sock" : "/nomoo/app.sock"))
            let secondary = (primary as NSString).deletingLastPathComponent + "/app-123-example.sock"
            for socket in [primary, secondary, "/tmp/isolated-tests/example.sock"] {
                let inherited = try AutomationSocket.clientPath(profile: profile, environment: ["NOMOO_SOCKET_PATH": socket])
                precondition(inherited == socket)
            }
            for env in [["NOMOO_SOCKET_PATH": primary], ["NOMOO_SOCKET_PATH": secondary],
                        ["NOMOO_PROFILE": profile.rawValue, "NOMOO_INSTANCE_ID": "parent"]] {
                do {
                    _ = try AutomationSocket.clientPath(profile: other, environment: env)
                    preconditionFailure("A helper must not silently target another profile.")
                } catch is AutomationError {}
            }
        }

        // Launching one app from another must not seed fresh terminals with
        // the calling session's IDs, root, socket, or packaged helper path.
        let context = TerminalContext(window: UUID(), workspace: UUID(), desk: UUID(), pane: UUID(),
                                      tab: UUID(), rootDirectory: URL(fileURLWithPath: "/tmp"))
        let helpers = "/tmp/Nomoo.app/Contents/Helpers"
        let parent = context.environment.merging(["NOMOO_SOCKET_PATH": "/tmp/parent.sock",
            "NOMOO_CLI_PATH": helpers + "/nomoo", "NOMOO_PANE_ID": UUID().uuidString]) { _, new in new }
        for (key, value) in parent { setenv(key, value, 1) }
        setenv("PATH", "/usr/bin:" + helpers + ":/bin", 1)
        setenv("NOMOO_ZIG", "keep", 1)
        TerminalContext.clearInheritedEnvironment()
        let env = ProcessInfo.processInfo.environment
        precondition(parent.keys.allSatisfy { env[$0] == nil })
        precondition(env["PATH"] == "/usr/bin:/bin" && env["NOMOO_ZIG"] == "keep")
        print("PASS dev and release profiles, CLI routing and inherited environment")
    }
}

import AppKit

// Subscribe before launch. Another application may become active between
// Nomoo's first key window and a later out-of-process window inspection.
let workspace = NSWorkspace.shared
var activated = Set<pid_t>()
let observer = workspace.notificationCenter.addObserver(
    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
) { notification in
    if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
        activated.insert(app.processIdentifier)
    }
}

let files = FileManager.default
func screenLocked() -> Bool? {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool
}
let lockedAtLaunch = screenLocked()
let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let socket = root.appendingPathComponent("s")
let config = NSWorkspace.OpenConfiguration()
config.createsNewApplicationInstance = true
config.arguments = ["--test-state-and-socket", root.appendingPathComponent("state").path, socket.path]
var instance: NSRunningApplication?
let app = URL(fileURLWithPath: ".build/releases/Nomoo-latest-dev/Nomoo.app")
let finder = CommandLine.arguments.contains("--open-folder")
let destination = root.appendingPathComponent("Finder 项目", isDirectory: true)
func launched(_ running: NSRunningApplication?, _ error: Error?) {
    if let error { print(error.localizedDescription) }
    instance = running
}
if finder {
    try files.createDirectory(at: destination, withIntermediateDirectories: false)
    workspace.open([destination], withApplicationAt: app, configuration: config, completionHandler: launched)
} else {
    workspace.openApplication(at: app, configuration: config, completionHandler: launched)
}

func visibleWindow(_ pid: pid_t) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                             kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.contains { info in
        guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
              info[kCGWindowLayer as String] as? Int == 0,
              let bounds = info[kCGWindowBounds as String] as? [String: NSNumber] else { return false }
        return (bounds["Width"]?.intValue ?? 0) > 300 && (bounds["Height"]?.intValue ?? 0) > 200
    }
}

var visible = false
let deadline = Date(timeIntervalSinceNow: 8)
while Date() < deadline {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    guard let pid = instance?.processIdentifier else { continue }
    if workspace.frontmostApplication?.processIdentifier == pid { activated.insert(pid) }
    if !visible { visible = visibleWindow(pid) }
    if visible && activated.contains(pid) && files.fileExists(atPath: socket.path) { break }
}
workspace.notificationCenter.removeObserver(observer)
guard let instance else { print("Launch failed"); exit(2) }
let ready = files.fileExists(atPath: socket.path)
print("Socket ready:",ready)
let pid = instance.processIdentifier
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
print("Visible:", visible, "activated:", activated.contains(pid),
      "still frontmost:", workspace.frontmostApplication?.processIdentifier == pid)
if !activated.contains(pid), lockedAtLaunch == true || screenLocked() == true {
    print("Screen locked during launch. Foreground activation requires an unlocked desktop.")
}
// Omit the optional benchmark report argument so the app goes through
// the normal configuration bootstrap in the empty test directory.
let missing = ["settings.jsonc", "keybindings.jsonc", "ghostty.conf"].filter { name in
    (try? Data(contentsOf: root.appendingPathComponent(name)).isEmpty) != false
}
print("Missing or empty first-launch files:", missing)
guard !instance.isTerminated, kill(pid, SIGUSR1) == 0 else {
    print("Instance exited before the quit request")
    exit(2)
}
for _ in 0..<100 where !instance.isTerminated {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
}
guard instance.isTerminated else { exit(2) }
// A non-empty file can still be invalid JSON, or just an empty window list.
struct FirstWindow: Decodable {
    struct Workspace: Decodable {
        struct Desk: Decodable { let id, focus: UUID }
        let id, selectedTab: UUID
        let rootDirectory: URL?
        let tabs: [Desk]
    }
    let selectedWorkspace: UUID
    let workspaces: [Workspace]
}
let windows = try? JSONDecoder().decode([FirstWindow].self, from: Data(contentsOf: root.appendingPathComponent("state")))
let saved = windows?.count == 1 && windows?.first.map { window in
    guard window.workspaces.count == 1, let workspace = window.workspaces.first,
          workspace.id == window.selectedWorkspace, workspace.tabs.count == 1 else { return false }
    return workspace.tabs.first?.id == workspace.selectedTab
} == true
let restoredRoot = windows?.first?.workspaces.first?.rootDirectory?.resolvingSymlinksInPath().path
let folderMatches = finder ? restoredRoot == destination.resolvingSymlinksInPath().path : restoredRoot == nil
if finder { print("Finder root on first launch:", folderMatches) }
let stopped = !files.fileExists(atPath: socket.path)
print("First quit saved selected workspace and desk:", saved, "removed socket:", stopped)
try files.removeItem(at: root)
exit(ready && visible && activated.contains(pid) && missing.isEmpty && saved && folderMatches && stopped ? 0 : 1)

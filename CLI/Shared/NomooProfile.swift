import Foundation

/// The final bundle identity selects storage and automation together. Both
/// development and distribution packages use optimized app and CLI binaries.
public enum NomooProfile: String, Sendable {
    case development = "dev"
    case release

    public static let applicationBundle: Bundle? = {
        if Bundle.main.bundleURL.pathExtension == "app" { return Bundle.main }
        guard let executable = Bundle.main.executableURL else { return nil }
        let helpers = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents" else { return nil }
        return Bundle(url: contents.deletingLastPathComponent())
    }()

    public static let current = NomooProfile(bundleIdentifier: applicationBundle?.bundleIdentifier)

    init(bundleIdentifier: String?) {
        self = bundleIdentifier == "dev.nomoo.app" ? .release : .development
    }

    var name: String { self == .release ? "Nomoo" : "Nomoo Dev" }
    var directoryName: String { self == .release ? "nomoo" : "nomoo-dev" }

    var configDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    var workspaceFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent("workspaces.json")
    }
}

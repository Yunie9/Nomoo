import Foundation

public struct WorkspaceRootResolution: Codable, Sendable, Equatable {
    public let mode: String
    public let root: String?
    public let reason: String
    public let source: String
    public let directories: [String]
    public let projects: [String]
    public let markers: [String:String]
}

public enum WorkspaceRootResolver {
    private static let markers = ["Package.swift","Cargo.toml","go.mod","settings.gradle","settings.gradle.kts","pom.xml","package.json","pyproject.toml"]

    public static func project(_ directory: URL) -> (URL, String?) {
        var path = directory.standardizedFileURL
        var nearest: (URL,String)?
        let fm = FileManager.default
        while path.path != "/" && path.path != NSHomeDirectory() {
            if fm.fileExists(atPath: path.appendingPathComponent(".git").path) { return (path,".git") }
            if nearest == nil, let marker = markers.first(where: {
                fm.fileExists(atPath: path.appendingPathComponent($0).path)
            }) { nearest = (path,marker) }
            path.deleteLastPathComponent()
        }
        if let nearest { return nearest }
        return (directory.standardizedFileURL,nil)
    }

    // Called from a worker or the CLI process. No enumeration or project code execution.
    public static func inspect(fixed: String?, terminals: [String], files: [String]) -> WorkspaceRootResolution {
        let fm = FileManager.default
        func valid(_ paths: [String]) -> [String] {
            Set(paths.map { URL(fileURLWithPath:$0,isDirectory:true).standardizedFileURL.path }).filter {
                var directory: ObjCBool = false
                return fm.fileExists(atPath:$0,isDirectory:&directory) && directory.boolValue && fm.isExecutableFile(atPath:$0)
            }.sorted()
        }
        let live = fixed == nil ? valid(terminals) : []
        let dirs = live.isEmpty && fixed == nil ? valid(files) : live
        var evidence = [String:String]()
        let roots = dirs.map { path -> String in
            let (base,marker) = project(URL(fileURLWithPath:path,isDirectory:true))
            evidence[base.path] = marker
            return base.path
        }
        let excluded = Set(["/","/Users",NSHomeDirectory(),"/tmp","/private/tmp","/var/tmp","/private/var/tmp",
                            fm.temporaryDirectory.standardizedFileURL.path])
        return resolve(fixed:fixed, directories:dirs, projects:roots, markers:evidence,
                       source:live.isEmpty ? "files" : "terminals", excluded:excluded)
    }

    static func resolve(fixed: String?, directories: [String], projects: [String], markers: [String:String],
                        source: String, excluded: Set<String>) -> WorkspaceRootResolution {
        if let fixed { return .init(mode:"fixed",root:fixed,reason:"fixed",source:"user",directories:[],projects:[],markers:[:]) }
        let roots = Set(projects).sorted()
        func result(_ path: String?, _ reason: String) -> WorkspaceRootResolution {
            .init(mode:"auto",root:path,reason:reason,source:roots.isEmpty ? "none" : source,
                  directories:Set(directories).sorted(),projects:roots,markers:markers)
        }
        guard var base = roots.first else { return result(nil,"no_directories") }
        while base != "/" && !roots.allSatisfy({ $0 == base || $0.hasPrefix(base + "/") }) {
            base = (base as NSString).deletingLastPathComponent
        }
        if excluded.contains(base) { return result(nil,"too_broad") }
        if roots.count > 1 { return result(base,"common_ancestor") }
        return result(base,markers[base] == nil ? "directory" : "shared_project_root")
    }
}

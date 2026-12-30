import AppKit

@MainActor
final class FileSearchModel {
    let searchField = NSSearchField()
    let scopeButton = NSPopUpButton()
    private let root: URL?
    private let exactRoot: Bool
    private let reference: String?
    private let recent: [URL]
    private var context: (String?,[String],[String])?
    private var project: URL?
    private var workspace: URL?
    private(set) var projects = [URL]()
    private(set) var activeRoot: URL?
    private(set) var allProjects = false
    private(set) var line: Int?
    private(set) var partial = false
    private var choices = [() -> Void]()
    private var render: ((URL?,[URL]?,String) -> Void)?
    private var scopeResolution: Task<Void,Never>?
    private var scan: Task<Void,Never>?
    private var matching: Task<Void,Never>?
    private var files: [Candidate]?
    private var seed = "", suffix = ""
    var recentDirectories = [URL]()
    var remember: ((URL) -> Void)?
    var chooseFolder: (() -> Void)?
    var revealSelection: (() -> Void)?
    private var resolving = false

    init(recent: [URL], root: URL?, exactRoot: Bool = false, reference: String? = nil) {
        self.root = root
        self.recent = recent
        self.reference = reference
        self.exactRoot = exactRoot
        if let reference, let query = FileReference.searchSeed(reference) {
            seed = query
            let path = FileReference.splitLocation(reference)?.name ?? reference
            let tail = path.split(separator:"/").reversed().prefix { !["...", "…", ".", ".."].contains($0) }
            suffix = "/" + tail.reversed().joined(separator:"/").lowercased()
        }
    }

    func configureScope(fixed: String?, terminals: [String], files: [String]) {
        context = (fixed,terminals,files)
    }

    func browse(_ changed: @escaping (URL?, [URL]?, String) -> Void) {
        render = changed
        searchField.stringValue = seed
        scopeButton.autoenablesItems = false
        scopeButton.target = self
        scopeButton.action = #selector(changeScope)
        activeRoot = root
        refreshLanguage()
        guard let root else {
            files = recent.map(Candidate.init)
            refreshResults()
            return
        }
        resolving = true
        refreshResults()
        let inputs = context
        let ref = reference
        scopeResolution = Task { [weak self] in
            let job = Task.detached(priority:.userInitiated) {
                let project = Self.projectRoot(root)
                let scope = Self.prefixRoot(ref,relativeTo:root)
                let info = inputs.map { WorkspaceRootResolver.inspect(fixed:nil,terminals:$0.1,files:$0.2) }
                let paths = (info?.projects ?? []).filter { !["/","/Users",NSHomeDirectory(),"/tmp","/private/tmp"].contains($0) }
                return (project,scope,inputs?.0 ?? info?.root,paths)
            }
            let (project,prefix,ws,paths) = await withTaskCancellationHandler(operation:{ await job.value }, onCancel:{ job.cancel() })
            guard let self, !Task.isCancelled else { return }
            scopeResolution = nil
            self.project = project
            workspace = ws.map { URL(fileURLWithPath:$0,isDirectory:true) }
            projects = paths.map { URL(fileURLWithPath:$0,isDirectory:true) }
            // Navigation may have started a scan while the scope was resolving.
            // Keep that selection and only fill in the remaining scope choices.
            guard resolving else { updateScope(); return }
            navigate(exactRoot ? root : prefix ?? project, remember:false)
        }
    }

    nonisolated private static func prefixRoot(_ reference:String?, relativeTo root:URL) -> URL? {
        guard let reference, !reference.contains("://"), reference.contains("/") else { return nil }
        let path = (FileReference.splitLocation(reference)?.name ?? reference) as NSString
        let parts = path.deletingLastPathComponent.components(separatedBy:"/")
        let prefix = parts.prefix { $0 != "..." && $0 != "…" }.joined(separator:"/")
        guard !prefix.isEmpty else { return nil }
        var url = URL(fileURLWithPath:(prefix as NSString).expandingTildeInPath,isDirectory:true,relativeTo:root).standardizedFileURL
        for _ in 0..<32 {
            if url.path == "/" || url.path == "/Users" || url.path == NSHomeDirectory() { return nil }
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath:url.path,isDirectory:&dir), dir.boolValue { return url }
            if url.path == root.path { break }
            url.deleteLastPathComponent()
            if url.path == root.path { break }
        }
        return nil
    }

    func stop() {
        scopeResolution?.cancel()
        scan?.cancel()
        matching?.cancel()
        render = nil
    }

    func navigate(_ directory:URL, remember:Bool = true, all:Bool = false) {
        scan?.cancel()
        scan = nil
        resolving = false
        files = nil
        partial = false
        activeRoot = directory.standardizedFileURL
        allProjects = all
        if remember && !all { self.remember?(directory) }
        updateScope()
        refreshResults()
    }

    func parentDirectory() {
        if let activeRoot { navigate(activeRoot.deletingLastPathComponent()) }
    }

    func refresh() {
        if let activeRoot { navigate(activeRoot,remember:false,all:allProjects) }
        else { refreshResults() }
    }

    func expandSearch() {
        if projects.count > 1 && !allProjects { navigate(activeRoot ?? projects[0],remember:false,all:true) }
        else if let activeRoot, activeRoot.path != "/" { parentDirectory() }
        else { chooseFolder?() }
    }

    @objc private func changeScope() {
        let index = scopeButton.indexOfSelectedItem
        guard choices.indices.contains(index) else { return }
        scopeButton.selectItem(at:0)
        choices[index]()
    }

    func refreshLanguage() {
        let title = localized(root == nil ? "Recent Files" : "Quick Open File")
        searchField.placeholderString = title
        searchField.setAccessibilityLabel(title)
        scopeButton.setAccessibilityLabel(localized("Search Scope"))
        updateScope()
    }

    private func updateScope() {
        scopeButton.removeAllItems()
        choices.removeAll()
        var seen = Set<String>()
        func item(_ title:String, _ action:@escaping () -> Void) {
            scopeButton.menu?.addItem(withTitle:title,action:nil,keyEquivalent:"")
            choices.append(action)
        }
        func directory(_ title:String, _ url:URL?) {
            guard let url, seen.insert(url.path).inserted else { return }
            item(title + " · " + (url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent)) { [weak self] in self?.navigate(url) }
            scopeButton.lastItem?.toolTip = url.path
        }
        if allProjects { item(localized("All Workspace Projects")) {} }
        else if activeRoot == nil { item(localized("Recent Files")) {} }
        directory(localized("Search Scope"),activeRoot)
        directory("↑",activeRoot?.deletingLastPathComponent())
        directory(localized("Current Directory"),root)
        directory(localized("Project"),project)
        directory(localized("Workspace"),workspace)
        if projects.count > 1 && !allProjects {
            item(localized("All Workspace Projects")) { [weak self] in self?.expandSearch() }
        }
        for url in projects { directory(localized("Project"),url) }
        for url in recentDirectories { directory(localized("Recent"),url) }
        if revealSelection != nil { item(localized("Reveal in File Tree")) { [weak self] in self?.revealSelection?() } }
        item(localized("Choose Folder…")) { [weak self] in self?.chooseFolder?() }
        scopeButton.selectItem(at:0)
        scopeButton.toolTip = allProjects ? projects.map(\.path).joined(separator:"\n") : activeRoot?.path
    }

    private struct Candidate: Sendable {
        let file: URL
        let name: String
        let path: String
        nonisolated init(_ file:URL) {
            self.file = file
            name = file.lastPathComponent.lowercased()
            path = file.path.lowercased()
        }
    }

    func refreshResults() {
        matching?.cancel()
        matching = nil
        let query = searchField.stringValue
        let location = FileReference.splitLocation(query)
        line = location?.line
        guard !resolving else { render?(activeRoot,[],localized("Searching…")); return }
        if query.isEmpty, let activeRoot, !allProjects {
            scan?.cancel()
            scan = nil
            render?(activeRoot,nil,"")
            return
        }
        guard let files else {
            render?(activeRoot,[],localized("Searching…"))
            guard scan == nil, let activeRoot else { return }
            let roots = allProjects ? projects : [activeRoot]
            let recent = recent
            scan = Task { [weak self] in
                let job = Task.detached(priority:.userInitiated) {
                    var found = [URL](), partial = false, paths = Set<String>()
                    for base in roots {
                        if Task.isCancelled { break }
                        let result = Self.list(base,limit:20000-found.count)
                        partial = partial || result.1
                        for file in result.0 where paths.insert(file.path).inserted { found.append(file) }
                        if found.count >= 20000 { partial = true; break }
                    }
                    let first = recent.filter { paths.remove($0.path) != nil }
                    return ((first + found.filter { paths.contains($0.path) }).map(Candidate.init),partial)
                }
                let (items,incomplete) = await withTaskCancellationHandler(operation:{ await job.value },onCancel:{ job.cancel() })
                guard let self, !Task.isCancelled else { return }
                self.files = items
                partial = incomplete
                scan = nil
                refreshResults()
            }
            return
        }
        let term = (location?.name ?? query).lowercased()
        let tail = query == seed ? suffix : ""
        if files.count < 256 {
            render?(activeRoot,Self.filter(files,term,tail),localized("No matching files"))
            return
        }
        render?(activeRoot,[],localized("Searching…"))
        matching = Task { [weak self] in
            let job = Task.detached(priority:.userInitiated) { Self.filter(files,term,tail) }
            let result = await withTaskCancellationHandler(operation:{ await job.value },onCancel:{ job.cancel() })
            guard let self, !Task.isCancelled else { return }
            matching = nil
            render?(activeRoot,result,localized("No matching files"))
        }
    }

    nonisolated static func projectRoot(_ directory: URL) -> URL {
        WorkspaceRootResolver.project(directory).0
    }

    nonisolated static func list(_ root: URL, limit: Int = 20000) -> ([URL],Bool) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey]
        let skip = Set(["node_modules","DerivedData","Pods","target","build","dist","vendor","__pycache__"])
        var omitted = false
        let shallow = ["/",NSHomeDirectory(),"/Users","/private/tmp","/tmp"].contains(root.standardizedFileURL.path)
        var flags: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles,.skipsPackageDescendants]
        if shallow { flags.insert(.skipsSubdirectoryDescendants) }
        guard let entries = FileManager.default.enumerator(at:root,includingPropertiesForKeys:Array(keys),options:flags,errorHandler:{ _,_ in omitted = true; return true })
        else { return ([],true) }
        var found = [URL]()
        for case let url as URL in entries {
            if Task.isCancelled || found.count >= limit { return (found,true) }
            guard let values = try? url.resourceValues(forKeys:keys), values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                if skip.contains(url.lastPathComponent) { omitted = true; entries.skipDescendants() }
            } else if values.isRegularFile == true { found.append(url.standardizedFileURL) }
        }
        return (found,shallow || omitted)
    }

    nonisolated private static func filter(_ files:[Candidate], _ term:String, _ suffix:String) -> [URL] {
        let words = term.split(separator:" ")
        var tails = [URL](), fullNames = [URL]()
        var exact = [URL](), names = [URL](), paths = [URL]()
        for item in files {
            if Task.isCancelled { return [] }
            let name = item.name, file = item.file
            if name == term {
                if !suffix.isEmpty && item.path.hasSuffix(suffix) { tails.append(file) }
                else { fullNames.append(file) }
            } else if words.isEmpty || (words.count == 1 && name.hasPrefix(words[0])) { exact.append(file) }
            else if words.allSatisfy({ name.contains($0) }) { names.append(file) }
            else if words.allSatisfy({ item.path.contains($0) }) { paths.append(file) }
        }
        return tails + fullNames + exact + names + paths
    }
}

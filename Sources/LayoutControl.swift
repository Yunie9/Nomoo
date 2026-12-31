import AppKit

extension NomooCore {
    func layout(_ request: LayoutRequest) -> AutomationReply {
        var reply = AutomationReply(success:true)
        do {
            try request.validate()
            reply.payload = try performLayout(request)
        } catch {
            reply.success = false
            reply.payload = nil
            reply.code = (error as? Failure)?.code ?? "INVALID_ARGUMENT"
            reply.message = (error as? Failure)?.message ?? error.localizedDescription
        }
        return reply
    }

    private func performLayout(_ request: LayoutRequest) throws -> Data {
        let missing = Failure("TARGET_GONE","The layout target is unavailable.")
        let blocked = Failure("CONFLICT","The change would disrupt input or cannot fit the current layout.")
        let template = try request.template.map { text in
            guard let directory = request.directory else { throw AutomationError("Missing template base directory.") }
            return try LayoutTemplate.decode(text, directory:directory)
        }
        if request.action == "layout.check", let template {
            return try JSONSerialization.data(withJSONObject:[
                "valid":true, "panes":template.layout.panes.count, "tabs":template.layout.contents.count
            ])
        }
        let rows = try snapshot()
        var query = CoreRequest("get")
        query.source = request.source
        query.session = request.session
        query.instance = request.instance
        let item = try resolve(request.target, request.kind, for: query, in: rows)
        guard let window = owner(of:item),
              let wsID = item.reference(.workspace).flatMap(CoreKind.workspace.decode),
              let workspace = window.state.workspaces.first(where:{ $0.id == wsID }) else { throw missing }
        let desk = workspace.desks.first { CoreKind.desk.id($0.id) == item.reference(.desk) }
        if request.action == "layout.export", let desk {
            return try LayoutTemplate.export(desk, window:window)
        }
        guard window.acceptsAutomation else { throw Failure("BUSY", "Window unavailable.") }
        func updated(_ kind:CoreKind, _ id:UUID) throws -> Data {
            let result = try resolve(kind.id(id), kind, for: query, in: snapshot())
            return try JSONEncoder().encode(withDirectory(result))
        }
        if let template {
            guard window.appendLayout(template,to:workspace.id) else { throw blocked }
            return try updated(.desk,template.id)
        }
        guard let desk, let targetID = item.selectedTabId ?? item.reference(.tab),
              let target = CoreKind.tab.decode(targetID), let pane = desk.layout.containing(target) else { throw missing }
        let direction = request.direction ?? "right"
        let axis: SplitAxis = ["up","down"].contains(direction) ? .stacked : .sideBySide
        let before = ["left","up"].contains(direction)
        let ratio = request.ratio ?? 0.5
        if request.action == "pane.split" {
            let cwd = request.directory.map { URL(fileURLWithPath:$0,isDirectory:true) }
            guard cwd.map(WorkspaceState.usableDirectory) ?? true else { throw AutomationError("Invalid directory.") }
            switch window.splitTerminal(axis, target: target, before: before, ratio: ratio, directory: cwd,
                                        title: request.title, background: true) {
            case .success(let id): return try updated(.tab, id)
            case .failure(let reason): throw Failure("CONFLICT", reason.rawValue)
            }
        }
        if request.action == "pane.resize" {
            guard let layout = desk.layout.resizing(pane.id, share:ratio),
                  window.changeLayout(layout,desk:desk.id,workspace:wsID) else { throw blocked }
            return try updated(.pane,pane.id)
        }
        guard let kind = request.destinationKind, let reference = request.destination else { throw missing }
        let other = try resolve(reference, kind, for: query, in: rows)
        guard other.workspaceId == item.workspaceId else {
            throw Failure("CONFLICT", "The destination must be in the same workspace.")
        }
        guard var destination = (other.selectedTabId ?? other.focusedTabId).flatMap(CoreKind.tab.decode) else { throw missing }
        if request.kind == .tab {
            // Splitting the selected tab out of its own pane needs a surviving anchor.
            if request.action == "tab.split", destination == target,
               let neighbour = pane.tabs.first(where:{ $0.id != target }) { destination = neighbour.id }
            guard window.move(target,beside:destination,axis:axis,before:before,merge:request.action == "tab.move",
                              ratio:ratio,background:true) else { throw blocked }
            return try updated(.tab,target)
        }
        guard let otherPane = desk.layout.containing(destination), otherPane.id != pane.id else {
            throw Failure("CONFLICT", "Choose two different panes of the same desk.")
        }
        let merge = request.action == "pane.merge"
        let layout = desk.layout.combining(pane,with:otherPane,merge:merge,focus:desk.focus)
        guard window.changeLayout(layout,desk:desk.id,workspace:wsID) else { throw blocked }
        return try updated(.pane,merge ? otherPane.id : pane.id)
    }
}

/// A template contains only structure, user-assigned titles and paths. Never decode live session state.
private enum LayoutTemplate {
    typealias Object = [String:Any]

    static func decode(_ text:String, directory:String) throws -> DeskState {
        let invalid = AutomationError("Expected a version 1 layout with binary splits and nonempty terminal or file tabs.")
        guard let root = try JSONSerialization.jsonObject(with:Data(text.utf8)) as? Object else { throw invalid }
        let base = URL(fileURLWithPath:directory,isDirectory:true)
        func number(_ value:Any?) throws -> Double {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { throw invalid }
            return n.doubleValue
        }
        func index(_ value:Any?, count:Int) throws -> Int {
            guard let value else { return 0 }
            guard let i = Int(exactly:try number(value)), (0..<count).contains(i) else { throw invalid }
            return i
        }
        func title(_ object:Object) throws -> String? {
            guard let value = object["title"] else { return nil }
            guard let s = value as? String, AutomationRequest.isLabel(s,limit:200) else { throw invalid }
            return s
        }
        func path(_ value:Any?) throws -> URL {
            guard let s = value as? String, !s.isEmpty, !s.utf8.contains(0) else { throw invalid }
            return URL(fileURLWithPath:s,relativeTo:base).absoluteURL.standardized
        }
        var files = Set<String>()
        var count = 0
        func tab(_ object:Object) throws -> ContentTab {
            count += 1
            guard count <= 64 else { throw AutomationError("A layout supports at most 64 tabs.") }
            let name = try title(object)
            if object["type"] as? String == "file" {
                guard Set(object.keys).isSubset(of:["type","title","path"]) else { throw invalid }
                let file = try path(object["path"])
                guard (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true,
                      files.insert(file.resolvingSymlinksInPath().path).inserted else {
                    throw AutomationError("Missing or duplicate file in layout.")
                }
                return ContentTab(directory:file.deletingLastPathComponent(),file:file,title:name)
            }
            guard object["type"] as? String == "terminal",
                  Set(object.keys).isSubset(of:["type","title","cwd"]) else { throw invalid }
            let cwd = try object["cwd"].map(path) ?? base
            guard WorkspaceState.usableDirectory(cwd) else { throw AutomationError("Inaccessible layout directory.") }
            return ContentTab(directory:cwd,title:name)
        }
        func layout(_ object:Object, depth:Int) throws -> SplitLayout {
            guard depth <= 12 else { throw AutomationError("Layout nested too deeply.") }
            let keys = Set(object.keys).subtracting(depth == 0 ? ["title","version","focus"] : [])
            if let children = object["children"] as? [Object] {
                guard keys.isSubset(of:["split","children","ratio"]), children.count == 2,
                      let axis = object["split"] as? String, ["horizontal","vertical"].contains(axis) else { throw invalid }
                let ratio = try object["ratio"].map(number) ?? 0.5
                guard (0.1...0.9).contains(ratio) else { throw invalid }
                return try .pair(UUID(),axis == "horizontal" ? .sideBySide : .stacked,ratio,
                                 layout(children[0],depth:depth+1),layout(children[1],depth:depth+1))
            }
            guard keys.isSubset(of:["tabs","selected"]), let list = object["tabs"] as? [Object], !list.isEmpty else { throw invalid }
            let tabs = try list.map(tab)
            var pane = PaneState(tabs[0])
            pane.tabs = tabs
            pane.selected = tabs[try index(object["selected"],count:tabs.count)].id
            return .terminal(pane)
        }
        guard try number(root["version"]) == 1 else { throw invalid }
        let tree = try layout(root, depth:0)
        let panes = tree.panes
        var desk = DeskState(pane:panes[0].tabs[0])
        desk.layout = tree
        desk.focus = panes[try index(root["focus"],count:panes.count)].selected
        desk.title = try title(root)
        return desk
    }

    @MainActor static func export(_ desk:DeskState, window:WorkspaceWindow) throws -> Data {
        func node(_ tree:SplitLayout) -> Object {
            switch tree {
            case .pair(_,let axis,let ratio,let first,let second):
                return ["split":axis == .sideBySide ? "horizontal" : "vertical",
                        "ratio":ratio,"children":[node(first),node(second)]]
            case .terminal(let pane):
                let tabs = pane.tabs.map { tab -> Object in
                    var values = Object()
                    if let file = tab.file {
                        values["type"] = "file"
                        values["path"] = file.path
                    } else {
                        values["type"] = "terminal"
                        values["cwd"] = (window.terminal(for:tab.id)?.workingDirectory ?? tab.directory).standardized.path
                    }
                    values["title"] = tab.title
                    return values
                }
                return ["tabs":tabs, "selected":pane.tabs.firstIndex(where:{ $0.id == pane.selected }) ?? 0]
            }
        }
        var object = node(desk.layout)
        object["version"] = 1
        object["title"] = desk.title
        object["focus"] = desk.layout.panes.firstIndex(where:{ $0.selected == desk.focus }) ?? 0
        return try JSONSerialization.data(withJSONObject:object,options:[.withoutEscapingSlashes,.sortedKeys])
    }
}

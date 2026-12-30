import ArgumentParser
import Foundation
import NomooAutomation

private struct BatchOptions: ParsableArguments {
    @Argument var file: String?
    @Flag var continueOnError = false
    @OptionGroup var common: CLIOptions
}

private struct Step {
    let id: String
    let action: String
    let params: [String:Any]
    private(set) var dependencies = Set<String>()

    init(_ raw: [String:Any], prior: Set<String>) throws {
        guard let id = raw["id"] as? String, !prior.contains(id),
              id.range(of:"^[A-Za-z][A-Za-z0-9_-]{0,39}\\z",options:.regularExpression) != nil,
              let action = raw["action"] as? String,
              Set(raw.keys).isSubset(of:["id","action","params"]),
              let params = (raw["params"] ?? [String:Any]()) as? [String:Any]
        else { throw AutomationError("Expected a unique step ID, action and params.") }
        self.id = id
        self.action = action
        self.params = params
        for (key,value) in params {
            if action == "notify" && key == "silent" {
                guard let flag = value as? NSNumber, String(cString:flag.objCType) == "c" else {
                    throw AutomationError("silent must be a boolean.")
                }
            } else if !(value is String) {
                guard let ref = value as? [String:String], ref.count == 1,
                      let path = ref["$ref"]?.components(separatedBy:"."), path.count > 1,
                      path.allSatisfy({ !$0.isEmpty }), prior.contains(path[0]) else {
                    throw AutomationError("Step \(id) requires strings or references to earlier steps.")
                }
                dependencies.insert(path[0])
            }
        }
        // Validate every action and option combination before sending the first request.
        try CLIOptions.preflight(request(nil))
    }

    func request(_ results:[String:Any]?) throws -> AutomationRequest {
        var p = [String:String]()
        for (key, value) in params where key != "silent" || action != "notify" {
            if let text = value as? String { p[key] = text; continue }
            guard let results else {
                // References have no value yet. Use a valid enum member only for
                // the shape check, then revalidate the actual result at dispatch.
                p[key] = action == "notify" && key == "kind" ? "waiting" : "reference"
                continue
            }
            guard let path = (value as? [String:String])?["$ref"] else { throw AutomationError("Missing reference.") }
            var current:Any = results
            for segment in path.components(separatedBy:".") {
                guard let child = (current as? [String:Any])?[segment] else { throw AutomationError("Missing result \(path).") }
                current = child
            }
            guard let text = current as? String else { throw AutomationError("Expected a string result at \(path).") }
            p[key] = text
        }
        let env = ProcessInfo.processInfo.environment
        let source = env["NOMOO_TAB_ID"] ?? env["NOMOO_PANE_ID"]
        let session = env["NOMOO_SESSION_ID"]
        let instance = env["NOMOO_INSTANCE_ID"]
        var request = AutomationRequest(action:.core)
        if action == "notify" {
            var notice = NoticeRequest("notify")
            notice.source = source
            notice.session = session
            notice.instance = instance
            notice.tab = p.removeValue(forKey:"tab")
            notice.title = p.removeValue(forKey:"title")
            notice.body = p.removeValue(forKey:"body")
            notice.kind = p.removeValue(forKey:"kind")
            notice.requestId = p.removeValue(forKey:"requestId")
            notice.silent = params["silent"] as? Bool ?? false
            request.action = .activity
            request.activity = notice
        } else {
            let parts = action.components(separatedBy:".")
            var q = CoreRequest(action)
            q.source = source
            q.session = session
            q.instance = instance
            if action == "file.open", let path = p.removeValue(forKey:"path"), !path.isEmpty {
                q.file = URL(fileURLWithPath:path).standardizedFileURL.path
                q.reference = p.removeValue(forKey:"tab")
            } else {
                guard parts.count == 2, let kind = CoreKind(rawValue:parts[0]), CoreRequest.editable.contains(kind),
                      ["new","get","set","focus"].contains(parts[1]) else { throw AutomationError("Unsupported batch action \(action).") }
                q.action = parts[1]
                q.kind = kind
                if q.action == "new" {
                    for parent in CoreRequest.parents(for:kind) {
                        q.scopes[parent] = p.removeValue(forKey:parent.rawValue)
                    }
                    let cwd = p.removeValue(forKey:"cwd")
                    guard cwd?.isEmpty != true else { throw AutomationError("Empty working directory.") }
                    q.defaultCWD = cwd == nil
                    q.cwd = URL(fileURLWithPath:cwd ?? ".",isDirectory:true).standardizedFileURL.path
                } else {
                    guard let target = p.removeValue(forKey:"id"), !target.isEmpty else { throw AutomationError("Step \(id) requires an id.") }
                    q.reference = target
                }
                if let root = p.removeValue(forKey:"root") {
                    guard !root.isEmpty else { throw AutomationError("Empty root.") }
                    q.rootDirectory = URL(fileURLWithPath:root,isDirectory:true).standardizedFileURL.path
                }
                q.title = p.removeValue(forKey:"title")
                q.status = p.removeValue(forKey:"status")
            }
            request.core = q
        }
        guard p.isEmpty else { throw AutomationError("Unexpected step options in \(id): \(p.keys.sorted()).") }
        return request
    }

    func execute(_ results: [String:Any], using options: CLIOptions) throws -> Any {
        let reply = try options.perform(request(results))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let notice = reply.notices?.items.first {
            var value = try JSONSerialization.jsonObject(with:encoder.encode(notice)) as? [String:Any] ?? [:]
            value["accepted"] = true
            value["unread"] = notice.unread
            return value
        }
        let rows = reply.objects ?? []
        let items = try CoreCLI.serializedObjects(rows)
        guard let first = items.first else { throw AutomationError("Missing step result.") }
        if action.hasSuffix(".new") || action == "file.open" {
            var result = [String:Any]()
            for (row, item) in zip(rows,items) { result[row.type.rawValue] = item }
            return result
        }
        return first
    }
}

extension CoreCLI {
    static func batch(_ args:[String]) throws {
        let input = try BatchOptions.parseCLI(args)
        let handle = try input.file.map { $0 == "-" ? FileHandle.standardInput : try FileHandle(forReadingFrom:URL(fileURLWithPath:$0)) } ?? .standardInput
        defer { if handle !== FileHandle.standardInput { try? handle.close() } }
        var data = Data()
        while let chunk = try handle.read(upToCount:16*1024), !chunk.isEmpty {
            guard data.count + chunk.count <= 128*1024 else { throw AutomationError("Maximum batch size is 128 KiB.") }
            data.append(chunk)
        }
        guard let raw = try JSONSerialization.jsonObject(with:data) as? [[String:Any]], (1...32).contains(raw.count) else {
            throw AutomationError("Expected 1–32 batch steps.")
        }
        var seen = Set<String>()
        let steps = try raw.map { value in
            let step = try Step(value,prior:seen)
            seen.insert(step.id)
            return step
        }
        var results = [String:Any]()
        var report = [[String:Any]]()
        var failed: String?
        for step in steps {
            var entry: [String:Any] = ["id":step.id,"action":step.action]
            if failed != nil && (!input.continueOnError || !step.dependencies.isSubset(of:results.keys)) {
                entry["state"] = "skipped"
            } else {
                do {
                    let value = try step.execute(results, using:input.common)
                    results[step.id] = value
                    entry["data"] = value
                    entry["state"] = "completed"
                } catch {
                    let problem = error as? CLIRequestError ?? CLIRequestError(code:"INVALID_ARGUMENT",message:error.localizedDescription)
                    if failed == nil { failed = problem.code }
                    entry["state"] = "failed"
                    entry["error"] = ["code":problem.code,"message":problem.message]
                }
            }
            report.append(entry)
        }
        if let failed {
            if input.common.json {
                let failure: [String:Any] = ["code":failed,"retryable":false,
                    "message":"Batch failed. Inspect data before retrying."]
                print(try encode(["api":2,"ok":false,"requestId":UUID().uuidString,"data":report,"error":failure]))
            } else if !input.common.quiet { print(try encode(report)) }
            exit(codes[failed] ?? 1)
        }
        try output(report,input.common,text:try encode(report))
    }
}

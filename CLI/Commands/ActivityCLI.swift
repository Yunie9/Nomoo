import Foundation
import NomooAutomation

extension CoreCLI {
    static func notices(_ opts: Options) throws {
        var args = opts.arguments[...]
        let send = args.popFirst() == "notify"
        guard let action = send ? "notify" : args.popFirst(), send || NoticeRequest.actions.contains(action),
              args.count <= 1, opts.window == nil, opts.desk == nil, opts.pane == nil, opts.placement == nil,
              opts.status == nil, opts.cwd == nil, opts.root == nil, !opts.clearRoot, !opts.autoTitle, opts.meta.isEmpty, opts.unsetMeta.isEmpty else { throw AutomationError(usage) }
        let env = ProcessInfo.processInfo.environment
        var q = NoticeRequest(action)
        q.id = args.first
        q.kind = opts.kind
        q.title = opts.title
        q.body = opts.body
        q.requestId = opts.requestID
        q.tab = opts.tab
        q.workspace = opts.workspace
        q.source = env["NOMOO_TAB_ID"] ?? env["NOMOO_PANE_ID"]
        q.instance = env["NOMOO_INSTANCE_ID"]
        q.session = env["NOMOO_SESSION_ID"]
        q.next = opts.next
        q.silent = opts.silent
        q.read = opts.read
        q.unread = opts.unread
        q.limit = opts.limit ?? 50
        q.offset = opts.offset ?? 0
        var request = AutomationRequest(action: .activity)
        request.activity = q
        let reply = try opts.common.perform(request)
        guard let result = reply.notices else { throw AutomationError("Missing notification data.") }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try JSONSerialization.jsonObject(with: encoder.encode(result)) as? [String:Any],
              var items = data["items"] as? [[String:Any]] else { throw AutomationError("Invalid response.") }
        for index in items.indices { items[index]["unread"] = result.items[index].unread }
        data["items"] = items
        let text: String
        switch action {
        case "get", "focus", "notify":
            guard let item = result.items.first, let first = items.first else { throw AutomationError("Missing notification.") }
            data = first
            if send { data["accepted"] = true }
            text = send ? item.id : item.title + "  " + (item.body ?? "")
        case "list":
            text = result.items.map { ($0.unread ? "● " : "  ") + [$0.id,$0.kind,$0.title,$0.source].joined(separator:"  ") }.joined(separator:"\n")
        case "unread": text = String(result.unreadNotificationCount)
        default: text = String(result.affected)
        }
        try output(data, opts.common, text: text)
    }
}

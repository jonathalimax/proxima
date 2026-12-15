import Foundation
import Network
import ProximaCore

/// Minimal MCP server (Streamable HTTP, JSON responses) on 127.0.0.1:8898/mcp.
/// Lets Claude read captured traffic and manage Proxima rules.
@MainActor
final class MCPServer {
    static let port: UInt16 = 8898
    private let model: AppModel
    private var listener: NWListener?

    init(model: AppModel) { self.model = model }

    func start() {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        guard let port = NWEndpoint.Port(rawValue: Self.port),
              let l = try? NWListener(using: params, on: port) else { return }
        l.newConnectionHandler = { [weak self] conn in
            MainActor.assumeIsolated { self?.accept(conn) }
        }
        l.start(queue: .main)
        listener = l
    }

    // MARK: HTTP plumbing

    private struct HTTPReq { var method: String; var path: String; var headers: [String: String]; var body: Data }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: .main)
        read(conn, buffer: Data())
    }

    private func read(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            MainActor.assumeIsolated {
                guard let self else { return }
                var buf = buffer
                if let data { buf.append(data) }
                if let req = Self.parse(buf) {
                    self.handle(req, conn: conn)
                } else if err == nil && !done && buf.count < 8 << 20 {
                    self.read(conn, buffer: buf)
                } else {
                    conn.cancel()
                }
            }
        }
    }

    private static func parse(_ data: Data) -> HTTPReq? {
        guard let range = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[..<range.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            if let i = l.firstIndex(of: ":") {
                headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let len = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = range.upperBound
        guard data.count - bodyStart >= len else { return nil }
        return HTTPReq(method: String(first[0]), path: String(first[1]), headers: headers,
                       body: data.subdata(in: bodyStart..<(bodyStart + len)))
    }

    private func send(_ conn: NWConnection, status: Int, body: Data = Data()) {
        let reason = [200: "OK", 202: "Accepted", 204: "No Content", 400: "Bad Request", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed"][status] ?? "OK"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func handle(_ req: HTTPReq, conn: NWConnection) {
        // Local-only: refuse browsers (Origin) and DNS-rebinding hosts.
        let host = (req.headers["host"] ?? "").lowercased()
        guard req.headers["origin"] == nil,
              host.hasPrefix("127.0.0.1") || host.hasPrefix("localhost") || host.hasPrefix("[::1]") else {
            return send(conn, status: 403)
        }
        guard req.path.split(separator: "?").first.map(String.init) == "/mcp" else { return send(conn, status: 404) }
        guard req.method == "POST" else { return send(conn, status: 405) }
        guard let obj = try? JSONSerialization.jsonObject(with: req.body) else { return send(conn, status: 400) }

        let messages: [[String: Any]] = (obj as? [[String: Any]]) ?? ((obj as? [String: Any]).map { [$0] } ?? [])
        var responses: [[String: Any]] = []
        for m in messages { if let r = rpc(m) { responses.append(r) } }
        if responses.isEmpty { return send(conn, status: 202) }
        let out: Any = (obj is [Any]) ? responses : responses[0]
        send(conn, status: 200, body: (try? JSONSerialization.data(withJSONObject: out)) ?? Data())
    }

    // MARK: JSON-RPC

    private func rpc(_ msg: [String: Any]) -> [String: Any]? {
        guard let id = msg["id"] else { return nil }   // notification
        let method = msg["method"] as? String ?? ""
        let params = msg["params"] as? [String: Any] ?? [:]
        func ok(_ r: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": r] }
        switch method {
        case "initialize":
            return ok(["protocolVersion": (params["protocolVersion"] as? String) ?? "2025-03-26",
                       "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": "proxima", "version": "1.0"],
                       "instructions": "Proxima is a local HTTP(S) debugging proxy. Use list_flows/get_flow to inspect captured traffic, and the rule tools to Map Local, delay or throttle responses."])
        case "ping":
            return ok([:])
        case "tools/list":
            return ok(["tools": Self.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try call(name, args)
                return ok(["content": [["type": "text", "text": text]]])
            } catch {
                return ok(["content": [["type": "text", "text": "Error: \(error.localizedDescription)"]], "isError": true])
            }
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]]
        }
    }

    // MARK: Tools

    private struct ToolError: LocalizedError { let message: String; var errorDescription: String? { message } }

    private static func tool(_ name: String, _ desc: String, _ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["name": name, "description": desc,
         "inputSchema": ["type": "object", "properties": props, "required": required]]
    }
    private static let s: [String: Any] = ["type": "string"]
    private static let n: [String: Any] = ["type": "number"]
    private static let b: [String: Any] = ["type": "boolean"]

    private static let tools: [[String: Any]] = [
        tool("proxy_status", "Proxy running state, port, proxied domains, throttle, and rule counts."),
        tool("list_flows", "List captured requests (newest first), each with the app and device (Mac, simulator or physical device) it came from. Filter by host substring, app, text search, or errors only.",
             ["host": s, "app": s, "type": ["type": "string", "description": "API, HTML, JS, CSS, Images, Fonts, Media or Other"], "search": s, "scope": ["type": "string", "description": "Where to search: All (default), URL, Headers, Request, Response"], "errors_only": b, "limit": ["type": "integer", "description": "default 30, max 200"]]),
        tool("get_flow", "Full detail of one captured request: headers and bodies (bodies truncated to 20 KB).",
             ["id": ["type": "string", "description": "flow id (or its first 6+ characters)"]], required: ["id"]),
        tool("list_discovered_hosts", "Domains passing through the proxy that are NOT being proxied/decrypted (candidates to add with add_proxied_host), with request counts and the apps that used them."),
        tool("list_websocket_messages", "Messages exchanged on a captured WebSocket connection (use list_flows with type WS to find one). direction: sent (client→server) or received.",
             ["id": ["type": "string", "description": "flow id (or its first 6+ characters)"], "direction": ["type": "string", "enum": ["sent", "received"]],
              "limit": ["type": "integer", "description": "newest N messages, default 50, max 500"]], required: ["id"]),
        tool("clear_traffic", "Clear all captured traffic."),
        tool("list_rules", "List Map Local rules, delay rules, throttle, proxied domains and SSL bypass hosts."),
        tool("add_map_local", "Answer matching requests with a local response instead of the real server. Provide `body` (inline, e.g. JSON) or `file` (path). The host is added to Proxied Domains automatically.",
             ["host": s, "path": ["type": "string", "description": "path prefix, or with * wildcard"], "method": s,
              "query_contains": s, "status": ["type": "integer"], "body": s, "file": s, "content_type": s,
              "delay_seconds": n, "name": s, "reason": s], required: ["host"]),
        tool("add_delay", "Delay responses for matching requests (seconds, optional +/- jitter).",
             ["host": s, "app": ["type": "string", "description": "client app name, e.g. Rosie or Safari (optional)"], "path": s, "method": s, "seconds": n, "jitter": n, "name": s], required: ["seconds"]),
        tool("set_rule_enabled", "Enable or disable a Map Local or delay rule by id.",
             ["id": s, "enabled": b], required: ["id", "enabled"]),
        tool("delete_rule", "Delete a Map Local or delay rule by id.", ["id": s], required: ["id"]),
        tool("set_throttle", "Set the global network throttle: a preset name (No Throttle, Fast 4G, Slow 3G, Edge, Very Bad Network) or custom latency_seconds/download_kbps.",
             ["preset": s, "latency_seconds": n, "download_kbps": ["type": "integer"]]),
        tool("add_proxied_host", "Add a domain Proxima decrypts and records (wildcards like *.example.com ok).", ["host": s], required: ["host"]),
        tool("set_domain_mode", "Choose how a proxied domain is handled: inspect (decrypt and show requests) or tunnel (listed but never decrypted — SSL bypass for certificate-pinned apps). Adds the domain if needed.",
             ["host": s, "mode": ["type": "string", "enum": ["inspect", "tunnel"]]], required: ["host", "mode"]),
        tool("remove_proxied_host", "Stop proxying a domain.", ["host": s], required: ["host"]),
        tool("start_proxy", "Start the proxy."),
        tool("stop_proxy", "Stop the proxy (also turns off the macOS system proxy if Proxima enabled it)."),
    ]

    private func call(_ name: String, _ a: [String: Any]) throws -> String {
        switch name {
        case "proxy_status":
            return json([
                "running": model.status.isRunning, "port": model.status.port,
                "proxiedDomains": model.rules.includeHosts, "throttle": model.rules.throttle.name,
                "mapLocalRules": model.rules.mapLocal.count, "delayRules": model.rules.delays.count,
                "capturedRequests": model.order.count,
            ])
        case "list_flows":
            let host = (a["host"] as? String)?.lowercased()
            let appF = (a["app"] as? String)?.lowercased()
            let typeF = (a["type"] as? String)?.lowercased()
            let q = (a["search"] as? String)?.lowercased()
            let scope = (a["scope"] as? String).flatMap { v in SearchScope.allCases.first { $0.rawValue.lowercased() == v.lowercased() } } ?? .all
            let errorsOnly = a["errors_only"] as? Bool ?? false
            let limit = min(max(a["limit"] as? Int ?? 30, 1), 200)
            var out: [[String: Any]] = []
            for id in model.order.reversed() {
                guard let f = model.flows[id] else { continue }
                if let host, !f.host.lowercased().contains(host) { continue }
                if let typeF, ResourceType.of(f).rawValue.lowercased() != typeF { continue }
                if let appF, !(f.client?.app.lowercased().contains(appF) ?? false) { continue }
                if let q, !scope.matches(f, q) { continue }
                if errorsOnly, !(f.state == .failed || (f.statusCode ?? 0) >= 400) { continue }
                out.append(summary(f))
                if out.count >= limit { break }
            }
            return json(["count": out.count, "flows": out])
        case "get_flow":
            let key = (a["id"] as? String ?? "").lowercased()
            guard !key.isEmpty, let f = model.flows.values.first(where: { $0.id.uuidString.lowercased().hasPrefix(key) }) else {
                throw ToolError(message: "No flow with id \(key)")
            }
            var d = summary(f)
            d["requestHeaders"] = f.requestHeaders.map { "\($0.name): \($0.value)" }
            d["responseHeaders"] = f.responseHeaders.map { "\($0.name): \($0.value)" }
            d["requestBody"] = bodyText(f.requestBody)
            d["responseBody"] = bodyText(f.responseBody)
            return json(d)
        case "list_discovered_hosts":
            return json(["hosts": model.discoveredHosts().prefix(100).map {
                ["host": $0.host, "count": $0.count, "apps": Array($0.apps.keys), "lastSeen": ISO8601DateFormatter().string(from: $0.lastSeen)] as [String: Any]
            }])
        case "list_websocket_messages":
            let key = (a["id"] as? String ?? "").lowercased()
            guard !key.isEmpty, let f = model.flows.values.first(where: { $0.id.uuidString.lowercased().hasPrefix(key) }) else {
                throw ToolError(message: "No flow with id \(key)")
            }
            guard f.isWebSocket else { throw ToolError(message: "That request is not a WebSocket") }
            let limit = min(max(a["limit"] as? Int ?? 50, 1), 500)
            let dir = a["direction"] as? String
            let msgs = (model.wsMessages[f.id] ?? []).filter { dir == nil || $0.direction.rawValue == dir }.suffix(limit)
            return json(["url": f.url, "total": model.wsMessages[f.id]?.count ?? 0, "messages": msgs.map { m -> [String: Any] in
                var d: [String: Any] = ["direction": m.direction.rawValue, "type": m.kind.rawValue, "bytes": m.size,
                                        "time": ISO8601DateFormatter().string(from: m.time)]
                if let c = m.closeInfo { d["closeCode"] = c.code; d["closeReason"] = c.reason }
                else if let t = m.text { d["text"] = t.count > 4000 ? String(t.prefix(4000)) + "…[truncated]" : t }
                else { d["binaryPreviewHex"] = m.data.prefix(64).map { String(format: "%02x", $0) }.joined() }
                return d
            }])
        case "clear_traffic":
            model.clearAll(); return "Cleared."
        case "list_rules":
            let r = model.rules
            return json([
                "mapLocal": r.mapLocal.map { ["id": $0.id.uuidString, "name": $0.name, "enabled": $0.isEnabled,
                                              "match": matcherText($0.matcher), "status": $0.statusCode,
                                              "source": sourceText($0.source), "delay": $0.delay] as [String: Any] },
                "delays": r.delays.map { ["id": $0.id.uuidString, "name": $0.name, "enabled": $0.isEnabled,
                                          "match": matcherText($0.matcher), "seconds": $0.delay, "jitter": $0.jitter] as [String: Any] },
                "throttle": ["name": r.throttle.name, "latency": r.throttle.latency, "downloadKbps": r.throttle.downloadKbps as Any],
                "proxiedDomains": r.includeHosts, "sslBypass": r.sslBypassHosts,
            ])
        case "add_map_local":
            let host = (a["host"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty else { throw ToolError(message: "host is required") }
            let source: MapLocalRule.Source
            if let file = a["file"] as? String, !file.isEmpty { source = .file(path: file) }
            else if let body = a["body"] as? String { source = .inline(text: body) }
            else { throw ToolError(message: "Provide `body` or `file`") }
            let matcher = RequestMatcher(host: host, path: a["path"] as? String ?? "",
                                         method: (a["method"] as? String).flatMap { $0.isEmpty ? nil : $0.uppercased() },
                                         queryContains: a["query_contains"] as? String)
            var rule = MapLocalRule(name: a["name"] as? String ?? matcher.defaultRuleName, matcher: matcher, source: source,
                                    statusCode: a["status"] as? Int ?? 200, contentType: a["content_type"] as? String,
                                    delay: (a["delay_seconds"] as? Double) ?? 0)
            rule.reason = (a["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ensureProxied(host)
            model.addMapRule(rule)
            return "Added Map Local rule \(rule.id.uuidString) for \(matcherText(matcher))."
        case "add_delay":
            let host = (a["host"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let app = (a["app"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard !host.isEmpty || app != nil, let secs = (a["seconds"] as? Double) else { throw ToolError(message: "seconds and a host or app are required") }
            let matcher = RequestMatcher(host: host, path: a["path"] as? String ?? "",
                                         method: (a["method"] as? String).flatMap { $0.isEmpty ? nil : $0.uppercased() }, app: app)
            let rule = DelayRule(name: a["name"] as? String ?? "MCP delay \(host)", matcher: matcher, delay: secs,
                                 jitter: (a["jitter"] as? Double) ?? 0)
            if !host.isEmpty { ensureProxied(host) }
            model.addDelayRule(rule)
            return "Added delay rule \(rule.id.uuidString): \(secs)s for \(matcherText(matcher))."
        case "set_rule_enabled":
            guard let idStr = a["id"] as? String, let id = UUID(uuidString: idStr), let en = a["enabled"] as? Bool else {
                throw ToolError(message: "id and enabled are required")
            }
            var found = false
            model.updateRules { r in
                if let i = r.mapLocal.firstIndex(where: { $0.id == id }) { r.mapLocal[i].isEnabled = en; found = true }
                if let i = r.delays.firstIndex(where: { $0.id == id }) { r.delays[i].isEnabled = en; found = true }
            }
            if !found { throw ToolError(message: "No rule \(idStr)") }
            return en ? "Enabled." : "Disabled."
        case "delete_rule":
            guard let idStr = a["id"] as? String, let id = UUID(uuidString: idStr) else { throw ToolError(message: "id is required") }
            guard model.rules.mapLocal.contains(where: { $0.id == id }) || model.rules.delays.contains(where: { $0.id == id }) else {
                throw ToolError(message: "No rule \(idStr)")
            }
            model.deleteMapRule(id); model.deleteDelayRule(id)
            return "Deleted."
        case "set_throttle":
            if let preset = a["preset"] as? String {
                guard let p = ThrottleProfile.presets.first(where: { $0.name.caseInsensitiveCompare(preset) == .orderedSame }) else {
                    throw ToolError(message: "Unknown preset. Options: " + ThrottleProfile.presets.map(\.name).joined(separator: ", "))
                }
                model.setThrottle(p); return "Throttle: \(p.name)."
            }
            let p = ThrottleProfile(name: "Custom", latency: (a["latency_seconds"] as? Double) ?? 0, downloadKbps: a["download_kbps"] as? Int)
            model.setThrottle(p); return "Throttle: custom (\(p.latency)s latency, \(p.downloadKbps.map { "\($0) kbps" } ?? "unlimited"))."
        case "add_proxied_host":
            guard let h = a["host"] as? String, !h.isEmpty else { throw ToolError(message: "host is required") }
            model.addProxiedHost(h); return "Proxied domains: " + model.rules.includeHosts.joined(separator: ", ")
        case "set_domain_mode":
            guard let h = (a["host"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), !h.isEmpty,
                  let m = a["mode"] as? String, ["inspect", "tunnel"].contains(m) else { throw ToolError(message: "host and mode (inspect|tunnel) are required") }
            model.addProxiedHost(h, mode: m == "tunnel" ? .tunnel : .inspect)
            return "\(h): \(m)."
        case "remove_proxied_host":
            guard let h = a["host"] as? String, !h.isEmpty else { throw ToolError(message: "host is required") }
            model.removeProxiedHost(h.lowercased()); return "Proxied domains: " + model.rules.includeHosts.joined(separator: ", ")
        case "start_proxy":
            Task { await model.startProxy() }; return "Starting proxy on port \(model.port)."
        case "stop_proxy":
            Task { await model.stopProxy() }; return "Stopping proxy."
        default:
            throw ToolError(message: "Unknown tool \(name)")
        }
    }

    // MARK: Helpers

    private func ensureProxied(_ host: String) {
        if !model.rules.includeHosts.contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame }) {
            model.addProxiedHost(host)
        }
    }

    private func summary(_ f: Flow) -> [String: Any] {
        var d: [String: Any] = [
            "id": f.id.uuidString, "method": f.method, "url": f.url, "state": f.state.rawValue,
            "startedAt": ISO8601DateFormatter().string(from: f.startedAt), "responseBytes": f.responseSize,
        ]
        if let s = f.statusCode { d["status"] = s }
        if let t = f.duration { d["durationMs"] = Int(t * 1000) }
        if let r = f.appliedMapLocalRuleName { d["servedByMapLocal"] = r }
        if f.appliedDelay > 0 { d["injectedDelaySeconds"] = f.appliedDelay }
        if let e = f.errorMessage { d["error"] = e }
        d["type"] = ResourceType.of(f).rawValue
        if let c = f.client { d["app"] = c.app; d["device"] = c.device; d["source"] = c.kind.rawValue }
        if f.isTunnelOnly { d["tunnelOnly"] = true }
        if f.isWebSocket { d["websocket"] = true; d["messages"] = model.wsMessages[f.id]?.count ?? 0 }
        return d
    }

    private func bodyText(_ d: Data) -> String {
        if d.isEmpty { return "" }
        let cap = 20_000
        if let s = String(data: d.prefix(cap), encoding: .utf8) {
            return d.count > cap ? s + "\n…[truncated, \(d.count) bytes total]" : s
        }
        return "<binary, \(d.count) bytes>"
    }

    private func matcherText(_ m: RequestMatcher) -> String {
        [m.method, m.scheme.map { $0 + "://" }.map { $0 + m.host } ?? (m.host.isEmpty ? "*" : m.host) + m.path,
         m.queryContains.map { "?…\($0)…" }].compactMap { $0 }.joined(separator: " ")
    }

    private func sourceText(_ s: MapLocalRule.Source) -> String {
        switch s {
        case .file(let p): return "file: \(p)"
        case .inline(let t): return "inline (\(t.count) chars)"
        }
    }

    private func json(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: d, encoding: .utf8) else { return "\(obj)" }
        return s
    }
}

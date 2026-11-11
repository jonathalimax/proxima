import AppKit
import ProximaCore

/// Screenshot mode for the README / promo: `PROXIMA_DEMO_SHOTS=<dir>` fills the app with made-up traffic and rules
/// (nothing is read from or written to the real rules), saves one PNG per screen into <dir>, then quits.
/// The proxy and the MCP server are not started.
@MainActor
enum DemoMode {
    static var directory: String? { ProcessInfo.processInfo.environment["PROXIMA_DEMO_SHOTS"] }
    static var isOn: Bool { directory != nil }

    static func run(model: AppModel) async {
        guard let directory else { return }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let ids = seed(model)
        try? await Task.sleep(for: .seconds(1.5))
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { NSApp.terminate(nil); return }
        window.setFrame(NSRect(x: 60, y: 60, width: 1440, height: 900), display: true)
        NSApp.activate(ignoringOtherApps: true)

        let steps: [(String, () -> Void)] = [
            ("traffic",   { model.sidebar = .all; model.selectedFlowID = ids.json }),
            ("maplocal",  { model.sidebar = .mapLocal; model.selectedMapRuleID = ids.mapRule }),
            ("delay",     { model.sidebar = .delay; model.selectedDelayRuleID = ids.delayRule }),
            ("websocket", { model.sidebar = .all; model.selectedFlowID = ids.socket }),
            ("domains",   { model.sidebar = .proxied }),
            ("discovered", { model.sidebar = .discovered }),
        ]
        for (name, apply) in steps {
            apply()
            try? await Task.sleep(for: .seconds(1.6))
            snapshot(window, to: "\(directory)/\(name).png")
        }
        NSApp.terminate(nil)
    }

    private static func snapshot(_ window: NSWindow, to path: String) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func seed(_ model: AppModel) -> (json: UUID, socket: UUID, mapRule: UUID, delayRule: UUID) {
        let sim = ClientKey(kind: .simulator, device: "iPhone 17 Pro", app: "Acme")
        let phone = ClientKey(kind: .device, device: "192.168.1.24", app: "Acme")
        let safari = ClientKey(kind: .mac, device: "This Mac", app: "Safari")
        let profile = """
        {"id":913,"name":"Ada Lovelace","plan":"pro","credits":9999,"beta":true,"team":{"id":7,"name":"Rocket","seats":12,"owner":{"id":1,"email":"ada@acme.dev"}},"features":["map-local","delay","websocket"],"limits":{"projects":50,"requests":100000}}
        """
        var rules = RuleSet()
        rules.includeHosts = ["api.acme.dev", "cdn.acme.dev", "chat.acme.dev", "*.staging.acme.dev", "localhost", "pinned-bank.example.com"]
        rules.sslBypassHosts = ["pinned-bank.example.com"]
        let mapRule = MapLocalRule(name: "Pro plan user", matcher: RequestMatcher(host: "api.acme.dev", path: "/v2/me", method: "GET"),
                                   source: .inline(text: pretty(profile)), contentType: "application/json")
        let paywall = MapLocalRule(name: "Empty feed", matcher: RequestMatcher(host: "api.acme.dev", path: "/v2/feed*"),
                                   source: .inline(text: "{\n  \"items\": []\n}"), contentType: "application/json")
        let outage = MapLocalRule(name: "Checkout outage", isEnabled: false, matcher: RequestMatcher(host: "api.acme.dev", path: "/v2/checkout", method: "POST"),
                                  source: .inline(text: "{\n  \"error\": \"service_unavailable\"\n}"), statusCode: 503, contentType: "application/json")
        rules.mapLocal = [mapRule, paywall, outage]
        let delayRule = DelayRule(name: "Slow checkout", matcher: RequestMatcher(host: "api.acme.dev", path: "/v2/checkout", method: "POST"), delay: 3, jitter: 0.5)
        rules.delays = [delayRule,
                        DelayRule(name: "Laggy images", matcher: RequestMatcher(host: "cdn.acme.dev"), delay: 1.5),
                        DelayRule(name: "Everything from Acme", isEnabled: false, matcher: RequestMatcher(app: "Acme"), delay: 0.8)]
        if let slow = ThrottleProfile.presets.first(where: { $0.name.contains("3G") }) { rules.throttle = slow }
        model.rules = rules                                   // not written to the rule store on purpose
        model.status = ProxyStatus(isRunning: true, port: 8899, lanAddresses: ["192.168.1.10"])

        let start = Date().addingTimeInterval(-9)
        var n = 0
        func add(_ method: String, _ host: String, _ path: String, _ status: Int, _ type: String, _ body: String, _ ms: Double,
                 _ client: ClientKey, query: String? = nil, mapped: String? = nil, delay: Double = 0) -> UUID {
            var f = Flow(method: method, scheme: "https", host: host, port: 443, path: path, query: query,
                         requestHeaders: [HTTPHeader(name: "Host", value: host), HTTPHeader(name: "Accept", value: "*/*"),
                                          HTTPHeader(name: "Authorization", value: "Bearer demo-token"), HTTPHeader(name: "User-Agent", value: "Acme/4.2 CFNetwork")],
                         startedAt: start.addingTimeInterval(Double(n) * 0.37))
            n += 1
            f.statusCode = status; f.state = .completed; f.duration = ms / 1000 + delay
            f.responseHeaders = [HTTPHeader(name: "Content-Type", value: type), HTTPHeader(name: "Cache-Control", value: "no-store")]
            f.responseBody = Data(body.utf8); f.client = client; f.appliedMapLocalRuleName = mapped; f.appliedDelay = delay
            model.flows[f.id] = f; model.order.append(f.id)
            model.domainCounts[host, default: 0] += 1; model.appCounts[client, default: 0] += 1
            return f.id
        }
        let json = "application/json"
        _ = add("GET", "api.acme.dev", "/v2/config", 200, json, "{\"flags\":{\"newCheckout\":true}}", 62, sim)
        _ = add("POST", "api.acme.dev", "/v2/sessions", 201, json, "{\"token\":\"demo\"}", 214, sim)
        _ = add("GET", "cdn.acme.dev", "/app/main.js", 200, "application/javascript", "console.log('acme')", 48, safari)
        _ = add("GET", "cdn.acme.dev", "/app/styles.css", 200, "text/css", "body{margin:0}", 31, safari)
        _ = add("GET", "api.acme.dev", "/v2/feed", 200, json, "{\"items\":[]}", 9, phone, query: "page=1", mapped: "Empty feed")
        _ = add("GET", "cdn.acme.dev", "/img/hero@3x.png", 200, "image/png", "PNG", 1612, phone, delay: 1.5)
        _ = add("PUT", "api.acme.dev", "/v2/profile", 500, json, "{\"error\":\"internal\"}", 1204, sim)
        _ = add("POST", "api.acme.dev", "/v2/checkout", 200, json, "{\"order\":\"A-1042\",\"status\":\"paid\"}", 398, sim, delay: 3)
        _ = add("GET", "api.acme.dev", "/v2/notifications", 200, json, "{\"unread\":3}", 87, phone)
        _ = add("GET", "api.acme.dev", "/v2/search", 404, json, "{\"error\":\"not_found\"}", 73, safari, query: "q=rocket")
        var ws = Flow(method: "GET", scheme: "https", host: "chat.acme.dev", port: 443, path: "/socket.io/", query: "transport=websocket",
                      requestHeaders: [HTTPHeader(name: "Upgrade", value: "websocket")], startedAt: start.addingTimeInterval(Double(n) * 0.37))
        ws.statusCode = 101; ws.isWebSocket = true; ws.client = sim
        ws.responseHeaders = [HTTPHeader(name: "Upgrade", value: "websocket")]
        model.flows[ws.id] = ws; model.order.append(ws.id); model.domainCounts[ws.host, default: 0] += 1; model.appCounts[sim, default: 0] += 1
        n += 1
        let chat: [(WSMessage.Direction, String)] = [
            (.sent, "40{\"token\":\"demo-token\"}"), (.received, "40{\"sid\":\"x9Kq2aP\"}"),
            (.sent, "42[\"join\",{\"room\":7}]"), (.received, "42[\"joined\",{\"room\":7,\"members\":12}]"),
            (.sent, "42[\"typing\",{\"room\":7}]"), (.received, "42[\"message\",{\"id\":913,\"from\":\"Ada\",\"text\":\"ship it\"}]"),
            (.sent, "42[\"message\",{\"text\":\"deploying now\"}]"), (.received, "42[\"ack\",{\"id\":914}]"),
            (.sent, "42[\"heartbeat\"]"), (.received, "43[null]"),
            (.received, "42[\"message\",{\"id\":915,\"from\":\"Linus\",\"text\":\"looks good\"}]"), (.sent, "42[\"read\",{\"id\":915}]"),
        ]
        model.wsMessages[ws.id] = chat.enumerated().map { i, m in
            WSMessage(direction: m.0, kind: .text, data: Data(m.1.utf8), size: m.1.utf8.count, time: start.addingTimeInterval(4.5 + Double(i) * 0.31))
        }
        let me = add("GET", "api.acme.dev", "/v2/me", 200, json, profile, 12, sim, mapped: "Pro plan user")

        for (host, count, app) in [("firebaselogging-pa.googleapis.com", 214, "Acme"), ("api.revenuecat.com", 37, "Acme"), ("payments.acme.dev", 12, "Acme"),
                                   ("gateway.icloud.com", 96, "Safari"), ("fonts.gstatic.com", 18, "Safari"), ("api.segment.io", 44, "Acme")] {
            model.discovered[host] = DiscoveredHost(host: host, count: count, lastSeen: Date().addingTimeInterval(-Double(count) / 3), apps: [app: count])
        }
        return (me, ws.id, mapRule.id, delayRule.id)
    }

    private static func pretty(_ json: String) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return json }
        return String(decoding: data, as: UTF8.self)
    }
}

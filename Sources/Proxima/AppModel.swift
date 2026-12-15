import SwiftUI
import AppKit
import Observation
import ProximaCore

enum SidebarItem: Hashable {
    case all
    case domain(String)
    case mapLocal
    case delay
    case setup
    case proxied
    case app(ClientKey)
    case discovered
    case insights
}

struct DiscoveredHost: Identifiable, Hashable {
    var host: String
    var count = 0
    var lastSeen = Date()
    var apps: [String: Int] = [:]
    var id: String { host }
}

/// Which part of a request the traffic search looks in.
enum SearchScope: String, CaseIterable, Identifiable {
    case all = "All", url = "URL", headers = "Headers", request = "Request", response = "Response"
    var id: String { rawValue }

    /// `q` must already be lowercased.
    func matches(_ f: Flow, _ q: String) -> Bool {
        switch self {
        case .url: return Self.matchesURL(f, q)
        case .headers: return Self.matchesHeaders(f, q)
        case .request: return Self.contains(f.requestBody, q)
        case .response: return Self.contains(f.responseBody, q)
        case .all:
            return Self.matchesURL(f, q) || Self.matchesHeaders(f, q)
                || Self.contains(f.requestBody, q) || Self.contains(f.responseBody, q)
        }
    }

    private static func matchesURL(_ f: Flow, _ q: String) -> Bool {
        f.url.lowercased().contains(q) || f.method.lowercased().contains(q)
            || (f.statusCode.map { String($0) }?.contains(q) ?? false)
    }
    private static func matchesHeaders(_ f: Flow, _ q: String) -> Bool {
        (f.requestHeaders + f.responseHeaders).contains { "\($0.name): \($0.value)".lowercased().contains(q) }
    }
    private static func contains(_ d: Data, _ q: String) -> Bool {
        guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return false }
        return s.range(of: q, options: .caseInsensitive) != nil
    }
}

enum QuickFilter: String, CaseIterable, Identifiable {
    case all = "All requests", errors = "Errors only", local = "Map Local only", delayed = "Delayed only"
    var id: String { rawValue }
}

/// Kind of request, like the browser dev-tools "Fetch/XHR · Doc · JS · CSS · Img …" chips.
enum ResourceType: String, CaseIterable, Identifiable {
    case all = "All", api = "API", html = "HTML", js = "JS", css = "CSS", image = "Images", font = "Fonts", media = "Media", ws = "WS", other = "Other"
    var id: String { rawValue }

    static func of(_ f: Flow) -> ResourceType {
        if f.isWebSocket { return .ws }
        let ct = (f.contentType ?? "").lowercased()
        let dest = (f.requestHeader("Sec-Fetch-Dest") ?? "").lowercased()
        if ct.contains("json") || ct.contains("grpc") || ct.contains("graphql") { return .api }
        if ct.contains("html") { return .html }
        if ct.contains("javascript") || ct.contains("ecmascript") { return .js }
        if ct.contains("css") { return .css }
        if ct.hasPrefix("image/") { return .image }
        if ct.contains("font") { return .font }
        if ct.hasPrefix("video/") || ct.hasPrefix("audio/") { return .media }
        if ct.contains("xml") && !ct.contains("svg") { return .api }
        switch dest {
        case "document", "iframe", "frame": return .html
        case "script", "worker", "serviceworker": return .js
        case "style": return .css
        case "image": return .image
        case "font": return .font
        case "audio", "video", "track": return .media
        default: break
        }
        switch (f.path as NSString).pathExtension.lowercased() {
        case "html", "htm": return .html
        case "js", "mjs": return .js
        case "css": return .css
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "avif", "bmp": return .image
        case "woff", "woff2", "ttf", "otf", "eot": return .font
        case "mp4", "mov", "mp3", "m4a", "webm", "wav": return .media
        default: break
        }
        if dest == "empty" || f.method != "GET" || ct.hasPrefix("text/plain") { return .api }
        return ct.isEmpty && f.statusCode == nil ? .other : .other
    }
}

@MainActor
@Observable
final class AppModel {
    @ObservationIgnored let ruleStore = RuleStore()
    @ObservationIgnored let server: ProxyServer
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var systemProxyEnabledByUs = false
    @ObservationIgnored private let maxFlows = 5000
    @ObservationIgnored private var mcp: MCPServer?
    @ObservationIgnored private var statsSaveTask: Task<Void, Never>?
    @ObservationIgnored private var didAutoStart = false

    // Rules (mirrored from the store; always write through `updateRules`)
    var rules: RuleSet

    // Traffic
    var flows: [UUID: Flow] = [:]
    var order: [UUID] = []
    var domainCounts: [String: Int] = [:]
    var appCounts: [ClientKey: Int] = [:]
    var discovered: [String: DiscoveredHost] = [:]
    var wsMessages: [UUID: [WSMessage]] = [:]
    var collapsedSections: Set<String> = []
    var stats = UsageStats()
    var launchAtLogin = false
    var isRecording = true
    var newestFirst = true
    var quickFilter: QuickFilter = .all
    var typeFilter: ResourceType = .all
    var searchText = ""
    var searchScope: SearchScope = .all
    var ruleSearch = ""
    var domainSearch = ""
    var jumpToLatestToken = 0
    var formatJSONToken = 0

    // Navigation / selection
    var sidebar: SidebarItem? = .all
    var selectedFlowID: UUID?
    /// Set to open the Edit & Retry sheet.
    var replayDraft: ReplayDraft?
    var selectedMapRuleID: UUID?
    var selectedDelayRuleID: UUID?

    // Proxy / setup
    var status = ProxyStatus()
    var port = 8899
    var selectedLAN: String?
    var systemProxyOn = false
    var caTrusted = false
    var setupLog = ""
    var errorMessage: String?

    init() {
        ProxyLog.installProcessDiagnostics()
        server = ProxyServer(ruleStore: ruleStore)
        rules = ruleStore.rules
        stats = UsageStats.load()
        stats.launches += 1
        stats.save()
        launchAtLogin = LaunchAtLogin.isEnabled
        startListening()
        if !DemoMode.isOn {
            mcp = MCPServer(model: self)
            mcp?.start()
        }
        if ProcessInfo.processInfo.environment["PROXIMA_AUTOSTART"] != nil { Task { await self.startProxy() } }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cleanupOnQuit() }
        }
    }

    // MARK: Events

    private func startListening() {
        let stream = server.events
        eventTask = Task { [weak self] in
            for await event in stream {
                self?.handle(event)
            }
        }
    }

    private func handle(_ event: ProxyEvent) {
        switch event {
        case .flowStarted(let flow):
            guard isRecording else { return }
            flows[flow.id] = flow
            order.append(flow.id)
            domainCounts[flow.host, default: 0] += 1
            if let c = flow.client { appCounts[c, default: 0] += 1 }
            while order.count > maxFlows {
                let oldest = order.removeFirst()
                if let f = flows.removeValue(forKey: oldest) { decrement(f.host); decrement(app: f.client); wsMessages[oldest] = nil }
            }
        case .flowUpdated(let flow):
            guard let old = flows[flow.id] else { return }
            if old.state == .pending, flow.state != .pending, !flow.isTunnelOnly { countCompleted(flow) }
            flows[flow.id] = flow
        case .wsMessage(let flowID, let message):
            guard isRecording, flows[flowID] != nil else { return }
            wsMessages[flowID, default: []].append(message)
            if (wsMessages[flowID]?.count ?? 0) > 10_000 { wsMessages[flowID]?.removeFirst(1_000) }
        case .hostSeen(let host, _, let client):
            guard isRecording, !rules.isIncluded(host) else { return }
            var d = discovered[host] ?? DiscoveredHost(host: host)
            d.count += 1; d.lastSeen = Date()
            if let app = client?.app { d.apps[app, default: 0] += 1 }
            discovered[host] = d
            if discovered.count > 3000, let oldest = discovered.values.min(by: { $0.lastSeen < $1.lastSeen }) {
                discovered[oldest.host] = nil
            }
        }
    }

    // MARK: Usage stats

    func bumpStats(_ change: (inout UsageStats) -> Void) {
        var s = stats
        change(&s)
        stats = s
        statsSaveTask?.cancel()
        statsSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.stats.save() }
        }
    }

    private func countCompleted(_ f: Flow) {
        let failed = f.state == .failed || (f.statusCode ?? 0) >= 400
        bumpStats { s in
            s.totalRequests += 1
            s.updateToday { $0.requests += 1 }
            if f.appliedMapLocalRuleName != nil { s.mapLocalServed += 1; s.updateToday { $0.mapLocal += 1 } }
            if f.appliedDelay > 0 { s.delayedRequests += 1; s.delaySecondsInjected += f.appliedDelay; s.updateToday { $0.delayed += 1 } }
            if failed { s.errorsCaught += 1; s.updateToday { $0.errors += 1 } }
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do { try LaunchAtLogin.set(on) } catch { errorMessage = "Could not change Launch at Login: \(error.localizedDescription)" }
        launchAtLogin = LaunchAtLogin.isEnabled
        if on && LaunchAtLogin.needsApproval {
            errorMessage = "Allow Proxima in System Settings → General → Login Items to finish enabling Launch at Login."
        }
    }

    /// Starts the proxy once per app run (the window can be closed and reopened from the menu bar).
    func autoStartOnce() async {
        guard !didAutoStart else { return }
        didAutoStart = true
        if DemoMode.isOn { await DemoMode.run(model: self); return }
        await startProxy()
    }

    private func decrement(app: ClientKey?) {
        guard let app, let c = appCounts[app] else { return }
        if c <= 1 { appCounts[app] = nil } else { appCounts[app] = c - 1 }
    }

    private func decrement(_ host: String) {
        guard let c = domainCounts[host] else { return }
        if c <= 1 { domainCounts[host] = nil } else { domainCounts[host] = c - 1 }
    }

    /// What the Clear button removes: the selected domain / app, or everything on All Traffic and other pages.
    var clearScopeTitle: String {
        switch sidebar {
        case .domain(let h): return "Clear \(h)"
        case .app(let k): return "Clear \(k.app)"
        default: return "Clear all traffic"
        }
    }

    /// Clears only the selected domain or app. Use All Traffic to clear everything.
    func clear() {
        var match: ((Flow) -> Bool)?
        if case .domain(let h) = sidebar { match = { $0.host == h } }
        if case .app(let k) = sidebar { match = { $0.client == k } }
        guard let match else { return clearAll() }
        for id in order {
            guard let f = flows[id], match(f) else { continue }
            flows[id] = nil; wsMessages[id] = nil
            decrement(f.host); decrement(app: f.client)
        }
        order.removeAll { flows[$0] == nil }
        if let sel = selectedFlowID, flows[sel] == nil { selectedFlowID = nil }
        sidebar = .all   // the emptied domain/app row disappears from the sidebar
    }

    func clearAll() {
        flows = [:]
        order = []
        domainCounts = [:]
        appCounts = [:]
        wsMessages = [:]
        selectedFlowID = nil
        switch sidebar { case .domain, .app: sidebar = .all; default: break }
    }

    // MARK: Derived

    var domains: [(host: String, count: Int)] {
        domainCounts.map { (host: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.host < $1.host }
    }

    /// Apps seen so far, grouped by where they run (This Mac / each simulator / each device).
    var appGroups: [(title: String, kind: ClientKind, apps: [(key: ClientKey, count: Int)])] {
        var byDevice: [String: [(key: ClientKey, count: Int)]] = [:]
        var kinds: [String: ClientKind] = [:]
        for (k, c) in appCounts {
            let id = "\(k.kind.rawValue)|\(k.device)"
            byDevice[id, default: []].append((k, c)); kinds[id] = k.kind
        }
        func rank(_ k: ClientKind) -> Int { k == .simulator ? 0 : k == .device ? 1 : 2 }
        return byDevice.map { id, apps in
            let kind = kinds[id] ?? .mac
            let device = apps[0].key.device
            let title = kind == .simulator ? "\(device) (Simulator)" : kind == .device ? "Device \(device)" : device
            return (title: title, kind: kind, apps: apps.sorted { $0.count != $1.count ? $0.count > $1.count : $0.key.app < $1.key.app })
        }.sorted { rank($0.kind) != rank($1.kind) ? rank($0.kind) < rank($1.kind) : $0.title < $1.title }
    }

    /// Hosts passing through the proxy that are not on the Proxied Domains list.
    func discoveredHosts(matching q: String = "") -> [DiscoveredHost] {
        let needle = q.trimmingCharacters(in: .whitespaces).lowercased()
        return discovered.values
            .filter { !rules.isIncluded($0.host) }
            .filter { needle.isEmpty || $0.host.lowercased().contains(needle) || $0.apps.keys.contains { $0.lowercased().contains(needle) } }
            .sorted { $0.lastSeen > $1.lastSeen }
    }

    func sectionExpanded(_ id: String) -> Binding<Bool> {
        Binding(get: { !self.collapsedSections.contains(id) },
                set: { if $0 { self.collapsedSections.remove(id) } else { self.collapsedSections.insert(id) } })
    }

    // MARK: Keyboard-shortcut actions

    var filteredMapRules: [MapLocalRule] {
        let q = ruleSearch.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? rules.mapLocal : rules.mapLocal.filter { ($0.title + " " + matcherSummary($0.matcher)).lowercased().contains(q) }
    }
    var filteredDelayRules: [DelayRule] {
        let q = ruleSearch.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? rules.delays : rules.delays.filter { ($0.name + " " + matcherSummary($0.matcher)).lowercased().contains(q) }
    }
    var filteredProxiedHosts: [String] {
        let q = domainSearch.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? rules.includeHosts : rules.includeHosts.filter { $0.lowercased().contains(q) }
    }

    /// ⌘F: focus the search field of whatever screen is showing (or the find bar of a text editor).
    func focusSearch() {
        guard let window = NSApp.keyWindow else { NSSound.beep(); return }
        if let tv = window.firstResponder as? NSTextView, !tv.isFieldEditor {
            tv.usesFindBar = true
            let item = NSMenuItem()
            item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
            tv.performTextFinderAction(item)
            return
        }
        func find(_ v: NSView) -> NSSearchField? {
            if let f = v as? NSSearchField { return f }
            for s in v.subviews { if let f = find(s) { return f } }
            return nil
        }
        if let root = window.contentView?.superview ?? window.contentView, let field = find(root) {
            window.makeFirstResponder(field)
            field.selectText(nil)
        } else {
            NSSound.beep()   // this screen has nothing to filter
        }
    }

    func newRule() {
        if sidebar == .delay { addDelayRule() } else { sidebar = .mapLocal; addMapRule() }
    }

    func duplicateSelectedRule() {
        switch sidebar {
        case .delay:
            if let id = selectedDelayRuleID, var r = rules.delays.first(where: { $0.id == id }) { r.id = UUID(); r.name += " copy"; addDelayRule(r) }
        case .mapLocal:
            if let id = selectedMapRuleID, var r = rules.mapLocal.first(where: { $0.id == id }) { r.id = UUID(); r.name += " copy"; addMapRule(r) }
        default: break
        }
    }

    func toggleSelectedRule() {
        switch sidebar {
        case .delay:
            if let id = selectedDelayRuleID { updateRules { if let i = $0.delays.firstIndex(where: { $0.id == id }) { $0.delays[i].isEnabled.toggle() } } }
        case .mapLocal:
            if let id = selectedMapRuleID { updateRules { if let i = $0.mapLocal.firstIndex(where: { $0.id == id }) { $0.mapLocal[i].isEnabled.toggle() } } }
        default: break
        }
    }

    func deleteSelectedRule() {
        switch sidebar {
        case .delay: if let id = selectedDelayRuleID { deleteDelayRule(id) }
        case .mapLocal: if let id = selectedMapRuleID { deleteMapRule(id) }
        default: break
        }
    }

    func copyToPasteboard(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func delayApp(_ key: ClientKey) {
        addDelayRule(DelayRule(name: "Delay \(key.app)", matcher: RequestMatcher(app: key.app), delay: 2))
        sidebar = .delay
    }

    func delayDomain(_ host: String) {
        addDelayRule(DelayRule(name: "Delay \(host)", matcher: RequestMatcher(host: host), delay: 2))
        sidebar = .delay
    }

    /// Request counts per type for the current sidebar selection (ignores the type chip and search).
    var typeCounts: [ResourceType: Int] {
        var hostFilter: String?, appFilter: ClientKey?
        if case .domain(let h) = sidebar { hostFilter = h }
        if case .app(let k) = sidebar { appFilter = k }
        var out: [ResourceType: Int] = [:]
        for id in order {
            guard let f = flows[id] else { continue }
            if let h = hostFilter, f.host != h { continue }
            if let k = appFilter, f.client != k { continue }
            out[ResourceType.of(f), default: 0] += 1
            out[.all, default: 0] += 1
        }
        return out
    }

    var visibleFlows: [Flow] {
        var hostFilter: String?
        var appFilter: ClientKey?
        if case .domain(let h) = sidebar { hostFilter = h }
        if case .app(let k) = sidebar { appFilter = k }
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let ordered = newestFirst ? order.reversed() : order
        return ordered.compactMap { flows[$0] }.filter { f in
            if let h = hostFilter, f.host != h { return false }
            if let k = appFilter, f.client != k { return false }
            if typeFilter != .all, ResourceType.of(f) != typeFilter { return false }
            switch quickFilter {
            case .all: break
            case .errors: if !(f.state == .failed || (f.statusCode ?? 0) >= 400) { return false }
            case .local: if f.appliedMapLocalRuleName == nil { return false }
            case .delayed: if f.appliedDelay <= 0 { return false }
            }
            if q.isEmpty { return true }
            return searchScope.matches(f, q)
        }
    }

    var selectedFlow: Flow? { selectedFlowID.flatMap { flows[$0] } }

    var lanAddresses: [String] {
        status.lanAddresses.isEmpty ? NetworkInfo.lanIPv4Addresses() : status.lanAddresses
    }

    // MARK: Rules

    func updateRules(_ mutate: (inout RuleSet) -> Void) {
        var r = rules
        mutate(&r)
        rules = r
        ruleStore.rules = r
    }

    func mapRuleBinding(_ id: UUID) -> Binding<MapLocalRule> {
        Binding(
            get: { self.rules.mapLocal.first { $0.id == id } ?? MapLocalRule() },
            set: { new in
                self.updateRules { if let i = $0.mapLocal.firstIndex(where: { $0.id == id }) { $0.mapLocal[i] = new } }
            })
    }

    func delayRuleBinding(_ id: UUID) -> Binding<DelayRule> {
        Binding(
            get: { self.rules.delays.first { $0.id == id } ?? DelayRule() },
            set: { new in
                self.updateRules { if let i = $0.delays.firstIndex(where: { $0.id == id }) { $0.delays[i] = new } }
            })
    }

    func addMapRule(_ rule: MapLocalRule = MapLocalRule()) {
        updateRules { $0.mapLocal.append(rule) }
        bumpStats { $0.rulesCreated += 1 }
        selectedMapRuleID = rule.id
    }

    func deleteMapRule(_ id: UUID) {
        updateRules { $0.mapLocal.removeAll { $0.id == id } }
        if selectedMapRuleID == id { selectedMapRuleID = rules.mapLocal.first?.id }
    }

    func addDelayRule(_ rule: DelayRule = DelayRule()) {
        updateRules { $0.delays.append(rule) }
        bumpStats { $0.rulesCreated += 1 }
        selectedDelayRuleID = rule.id
    }

    func deleteDelayRule(_ id: UUID) {
        updateRules { $0.delays.removeAll { $0.id == id } }
        if selectedDelayRuleID == id { selectedDelayRuleID = rules.delays.first?.id }
    }

    // MARK: Proxied domains (the only hosts Proxima decrypts & records)

    enum DomainMode: String, CaseIterable, Identifiable {
        case inspect = "Inspect", tunnel = "Tunnel only"
        var id: String { rawValue }
    }

    /// Inspect = decrypted and fully visible. Tunnel only = connection is listed but never decrypted
    /// (SSL bypass — for apps that pin certificates).
    func domainMode(of host: String) -> DomainMode {
        rules.sslBypassHosts.contains(host) ? .tunnel : .inspect
    }

    func setDomainMode(_ host: String, _ mode: DomainMode) {
        updateRules { r in
            if !r.includeHosts.contains(host) { r.includeHosts.append(host) }   // keep it listed in Traffic
            switch mode {
            case .inspect: r.sslBypassHosts.removeAll { $0 == host }
            case .tunnel: if !r.sslBypassHosts.contains(host) { r.sslBypassHosts.append(host) }
            }
        }
    }

    /// Every domain the user manages: proxied ones, plus any legacy bypass-only entries.
    var domainEntries: [(host: String, mode: DomainMode)] {
        let q = domainSearch.trimmingCharacters(in: .whitespaces).lowercased()
        var hosts = rules.includeHosts
        for h in rules.sslBypassHosts where !hosts.contains(h) { hosts.append(h) }
        return hosts.filter { q.isEmpty || $0.lowercased().contains(q) }.map { ($0, domainMode(of: $0)) }
    }

    func addProxiedHost(_ raw: String, mode: DomainMode = .inspect) {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let u = URL(string: h), let host = u.host, h.contains("://") { h = host }
        h = h.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !h.isEmpty else { return }
        let isNew = !rules.includeHosts.contains(h)
        setDomainMode(h, mode)
        if isNew { bumpStats { $0.domainsProxied += 1 } }
    }

    func removeProxiedHost(_ host: String) {
        updateRules { r in
            r.includeHosts.removeAll { $0 == host }
            r.sslBypassHosts.removeAll { $0 == host }
        }
    }

    func setThrottle(_ profile: ThrottleProfile) {
        updateRules { $0.throttle = profile }
    }

    /// Creates a Map Local rule from a captured response and jumps to the editor.
    func mapLocal(from flow: Flow) {
        var rule = MapLocalRule(
            name: "",
            matcher: RequestMatcher(scheme: flow.scheme, host: flow.host, port: nil, path: flow.path,
                                    method: flow.method),
            statusCode: flow.statusCode ?? 200,
            contentType: flow.contentType)
        rule.name = rule.matcher.defaultRuleName
        let body = flow.responseBody
        if let text = String(data: body, encoding: .utf8) {
            rule.source = .inline(text: Self.prettyIfJSON(text, body))
        } else if !body.isEmpty {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Proxima/Mapped", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(UUID().uuidString).\(Self.fileExtension(for: flow.contentType))")
            do {
                try body.write(to: url)
                rule.source = .file(path: url.path)
            } catch {
                errorMessage = "Could not save response body: \(error.localizedDescription)"
                return
            }
        } else {
            rule.source = .inline(text: "")
        }
        addMapRule(rule)
        sidebar = .mapLocal
    }

    func delayHost(of flow: Flow) {
        addDelayRule(DelayRule(name: "Delay \(flow.host)", matcher: RequestMatcher(host: flow.host), delay: 2))
        sidebar = .delay
    }

    private static func prettyIfJSON(_ text: String, _ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let out = try? JSONSerialization.data(withJSONObject: obj,
                                                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]),
              let s = String(data: out, encoding: .utf8) else { return text }
        return s
    }

    private static func fileExtension(for contentType: String?) -> String {
        let ct = (contentType ?? "").lowercased()
        if ct.contains("json") { return "json" }
        if ct.contains("html") { return "html" }
        if ct.contains("xml") { return "xml" }
        if ct.contains("png") { return "png" }
        if ct.contains("jpeg") || ct.contains("jpg") { return "jpg" }
        if ct.contains("gif") { return "gif" }
        if ct.contains("webp") { return "webp" }
        if ct.contains("pdf") { return "pdf" }
        if ct.contains("text") { return "txt" }
        return "bin"
    }

    // MARK: Proxy control

    func startProxy() async {
        do {
            try await server.start(port: port)
        } catch {
            let inUse = (error as? NSError).map { $0.localizedDescription.contains("error 1") || $0.localizedDescription.contains("error 48") } ?? false
            errorMessage = inUse
                ? "Port \(port) is already in use (another proxy such as Proxyman may be running). Pick a different port in Setup."
                : "Could not start proxy on port \(port): \(error.localizedDescription)"
        }
        status = server.status
        if selectedLAN == nil { selectedLAN = lanAddresses.first }
        refreshSetupState()
    }

    func stopProxy() async {
        // Never leave the macOS system proxy pointing at a port nobody listens on.
        let p = status.port
        if systemProxyEnabledByUs || SystemProxy.isEnabled(port: p) {
            let err: String? = await Task.detached {
                do { try SystemProxy.disable(); return nil } catch { return error.localizedDescription }
            }.value
            if let err { errorMessage = "Proxima stopped, but the macOS system proxy is still on: \(err). Run scripts/proxy-off.sh." }
            else { systemProxyEnabledByUs = false }
            systemProxyOn = SystemProxy.isEnabled(port: p)
        }
        await server.stop()
        status = server.status
    }

    func toggleProxy() async {
        if status.isRunning { await stopProxy() } else { await startProxy() }
    }

    func refreshSetupState() {
        Task {
            let p = status.port
            let (trusted, sys) = await Task.detached {
                (CertificateAuthority.shared.isTrustedInKeychain, SystemProxy.isEnabled(port: p))
            }.value
            caTrusted = trusted
            systemProxyOn = sys
        }
    }

    func trustCertificate() {
        Task {
            let err: String? = await Task.detached {
                do { try CertificateAuthority.shared.trustInLoginKeychain(); return nil }
                catch { return error.localizedDescription }
            }.value
            if let err { errorMessage = "Could not trust certificate: \(err)" }
            refreshSetupState()
        }
    }

    func installOnSimulators() {
        Task {
            setupLog = "Installing certificate on booted simulators…"
            let log = await Task.detached { CertificateAuthority.shared.installOnBootedSimulators() }.value
            setupLog = log
        }
    }

    func setSystemProxy(_ on: Bool) {
        Task {
            let port = self.port
            let err: String? = await Task.detached {
                do {
                    if on { try SystemProxy.enable(port: port) } else { try SystemProxy.disable() }
                    return nil
                } catch { return error.localizedDescription }
            }.value
            if let err { errorMessage = err } else { systemProxyEnabledByUs = on }
            systemProxyOn = SystemProxy.isEnabled(port: port)
        }
    }

    private func cleanupOnQuit() {
        ProxyLog.write("quit requested (willTerminate)")
        stats.save()
        if systemProxyEnabledByUs { try? SystemProxy.disable() }
    }
}

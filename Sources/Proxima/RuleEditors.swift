import SwiftUI
import AppKit
import ProximaCore

// MARK: - Shared form pieces

struct MatcherSection: View {
    @Binding var matcher: RequestMatcher

    private var scheme: Binding<String> {
        Binding(get: { matcher.scheme ?? "" }, set: { matcher.scheme = $0.isEmpty ? nil : $0 })
    }
    private var method: Binding<String> {
        Binding(get: { matcher.method ?? "" }, set: { matcher.method = $0.isEmpty ? nil : $0 })
    }
    private var port: Binding<String> {
        Binding(get: { matcher.port.map(String.init) ?? "" }, set: { matcher.port = Int($0) })
    }
    private var query: Binding<String> {
        Binding(get: { matcher.queryContains ?? "" }, set: { matcher.queryContains = $0.isEmpty ? nil : $0 })
    }

    private var app: Binding<String> {
        Binding(get: { matcher.app ?? "" }, set: { matcher.app = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        Section("Match") {
            TextField("App", text: app, prompt: Text("Any app — e.g. Rosie, Safari (see sidebar)"))
            Picker("Scheme", selection: scheme) {
                Text("Any").tag("")
                Text("http").tag("http")
                Text("https").tag("https")
            }
            TextField("Host", text: $matcher.host, prompt: Text("api.example.com or *.example.com"))
            TextField("Port", text: port, prompt: Text("Any"))
            TextField("Path", text: $matcher.path, prompt: Text("/v1/users/*  (no wildcard = prefix)"))
            Picker("Method", selection: method) {
                Text("Any").tag("")
                ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"], id: \.self) { Text($0).tag($0) }
            }
            TextField("Query contains", text: query, prompt: Text("Optional"))
        }
    }
}

struct HeadersSection: View {
    @Binding var headers: [HTTPHeader]

    var body: some View {
        Section("Extra response headers") {
            ForEach(Array(headers.indices), id: \.self) { i in
                HStack {
                    TextField("Name", text: Binding(
                        get: { i < headers.count ? headers[i].name : "" },
                        set: { if i < headers.count { headers[i].name = $0 } }))
                        .textFieldStyle(.roundedBorder)
                    TextField("Value", text: Binding(
                        get: { i < headers.count ? headers[i].value : "" },
                        set: { if i < headers.count { headers[i].value = $0 } }))
                        .textFieldStyle(.roundedBorder)
                    Button(role: .destructive) {
                        if i < headers.count { headers.remove(at: i) }
                    } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless)
                }
            }
            Button {
                headers.append(HTTPHeader(name: "", value: ""))
            } label: { Label("Add Header", systemImage: "plus.circle") }
                .buttonStyle(.borderless)
        }
    }
}

struct DelaySlider: View {
    let title: String
    @Binding var value: TimeInterval
    var range: ClosedRange<Double> = 0...30

    var body: some View {
        HStack {
            Text(title)
            Slider(value: $value, in: range, step: 0.1)
            Text(String(format: "%.1f s", value))
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
        }
    }
}

/// Two-pane layout: rule list on the left, editor on the right.
struct RuleSplit<List: View, Editor: View>: View {
    @ViewBuilder var list: List
    @ViewBuilder var editor: Editor
    var body: some View {
        HSplitView {
            list.frame(minWidth: 270, idealWidth: 310, maxWidth: 420)
            editor.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct RuleRow: View {
    let name: String
    let subtitle: String
    let icon: String
    let color: Color
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(isOn ? color : .secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty ? "Untitled" : name).fontWeight(.medium).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        .opacity(isOn ? 1 : 0.6)
        .padding(.vertical, 3)
    }
}

func matcherSummary(_ m: RequestMatcher) -> String {
    let host = m.host.isEmpty ? "any host" : m.host
    return (m.app.map { "[\($0)] " } ?? "") + (m.method.map { "\($0) " } ?? "") + host + m.path
}

/// Row subtitle under a domain › path group: the host and path are already in the headers.
func mapRuleSubtitle(_ m: RequestMatcher) -> String {
    let parts = [m.app.map { "[\($0)]" }, m.method, m.queryContains.map { "?…\($0)" }].compactMap { $0 }
    return parts.isEmpty ? "Any request" : parts.joined(separator: " ")
}

/// Rules are grouped by the app they target, else by domain.
func ruleGroupKey(_ m: RequestMatcher) -> String {
    if let a = m.app?.trimmingCharacters(in: .whitespaces), !a.isEmpty { return "App · \(a)" }
    let h = m.host.trimmingCharacters(in: .whitespaces)
    return h.isEmpty ? "Any host" : h
}

func groupRules<R>(_ rules: [R], _ matcher: (R) -> RequestMatcher) -> [(key: String, rules: [R])] {
    var order: [String] = [], map: [String: [R]] = [:]
    for r in rules {
        let k = ruleGroupKey(matcher(r))
        if map[k] == nil { order.append(k) }
        map[k, default: []].append(r)
    }
    return order.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map { ($0, map[$0] ?? []) }
}

/// Domain first, then path within each domain. Rules that match the same host and path share a group.
func groupRulesByDomainAndPath<R>(_ rules: [R], _ matcher: (R) -> RequestMatcher)
    -> [(host: String, paths: [(path: String, rules: [R])])] {
    var hosts: [String: [String: [R]]] = [:]
    for r in rules {
        let m = matcher(r)
        let h = m.host.trimmingCharacters(in: .whitespaces)
        let p = m.path.trimmingCharacters(in: .whitespaces)
        hosts[h.isEmpty ? "Any host" : h, default: [:]][p.isEmpty ? "Any path" : p, default: []].append(r)
    }
    func ordered(_ a: String, _ b: String) -> Bool { a.localizedCaseInsensitiveCompare(b) == .orderedAscending }
    return hosts.keys.sorted(by: ordered).map { h in
        let byPath = hosts[h] ?? [:]
        return (h, byPath.keys.sorted(by: ordered).map { ($0, byPath[$0] ?? []) })
    }
}

struct RuleGroupLabel: View {
    let title: String
    let count: Int
    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text("\(count)").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Map Local

struct MapLocalView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        RuleSplit {
            VStack(spacing: 0) {
                List(selection: $model.selectedMapRuleID) {
                    ForEach(groupRulesByDomainAndPath(model.filteredMapRules, \.matcher), id: \.host) { domain in
                        Section(isExpanded: model.sectionExpanded("ml:" + domain.host)) {
                            ForEach(domain.paths, id: \.path) { group in
                                DisclosureGroup(isExpanded: model.sectionExpanded("ml:\(domain.host)|\(group.path)")) {
                                    ForEach(group.rules) { rule in
                                        RuleRow(name: rule.title, subtitle: mapRuleSubtitle(rule.matcher),
                                                icon: "doc.on.doc.fill", color: Theme.local,
                                                isOn: model.mapRuleBinding(rule.id).isEnabled)
                                            .tag(rule.id)
                                            .contextMenu { Button("Delete", role: .destructive) { model.deleteMapRule(rule.id) } }
                                    }
                                } label: {
                                    RuleGroupLabel(title: group.path, count: group.rules.count)
                                }
                            }
                        } header: {
                            RuleGroupLabel(title: domain.host, count: domain.paths.reduce(0) { $0 + $1.rules.count })
                        }
                    }
                }
                .listStyle(.sidebar)
                listFooter(add: { model.addMapRule() },
                           remove: { if let id = model.selectedMapRuleID { model.deleteMapRule(id) } },
                           canRemove: model.selectedMapRuleID != nil)
            }
        } editor: {
            if let id = model.selectedMapRuleID, model.rules.mapLocal.contains(where: { $0.id == id }) {
                MapLocalEditor(rule: model.mapRuleBinding(id)).id(id)
            } else {
                ContentUnavailableView {
                    Label("Map Local", systemImage: "doc.on.doc.fill")
                } description: {
                    Text("Answer matching requests with a local file or JSON — the server is never contacted.\nTip: right-click any captured request → “Map Local from this response”.")
                } actions: {
                    Button("Add Rule") { model.addMapRule() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .searchable(text: $model.ruleSearch, placement: .toolbar, prompt: "Filter rules  (\(Shortcuts.find.display))")
        .navigationTitle("Map Local")
        .navigationSubtitle("\(model.rules.mapLocal.filter(\.isEnabled).count) active")
        .onAppear {
            if model.selectedMapRuleID == nil { model.selectedMapRuleID = model.rules.mapLocal.first?.id }
        }
    }
}

struct MapLocalEditor: View {
    @Binding var rule: MapLocalRule
    @Environment(AppModel.self) private var model

    private enum Kind: String { case inline = "Inline", file = "File" }

    private var kind: Binding<Kind> {
        Binding(
            get: { if case .file = rule.source { return .file } else { return .inline } },
            set: { new in
                var r = rule                       // one atomic read-modify-write
                switch (new, r.source) {
                case (.file, .inline(let t)):
                    r.stashedInline = t
                    r.source = .file(path: r.stashedFile ?? "")
                case (.inline, .file(let p)):
                    r.stashedFile = p
                    r.source = .inline(text: r.stashedInline ?? "{\n  \n}")
                default: break
                }
                rule = r
            })
    }
    /// Keeps the other source's content around on every edit, so switching Inline ⇄ File never loses it.
    private var inlineText: Binding<String> {
        Binding(get: { if case .inline(let t) = rule.source { return t } else { return "" } },
                set: { var r = rule; r.source = .inline(text: $0); r.stashedInline = $0; rule = r })
    }
    private var filePath: Binding<String> {
        Binding(get: { if case .file(let p) = rule.source { return p } else { return "" } },
                set: { var r = rule; r.source = .file(path: $0); r.stashedFile = $0; rule = r })
    }
    private var contentType: Binding<String> {
        Binding(get: { rule.contentType ?? "" }, set: { rule.contentType = $0.isEmpty ? nil : $0 })
    }
    private var reason: Binding<String> {
        Binding(get: { rule.reason ?? "" }, set: { rule.reason = $0.isEmpty ? nil : $0 })
    }
    /// While the name is still the generated one, it follows edits to the method and path.
    private var matcherBinding: Binding<RequestMatcher> {
        Binding(get: { rule.matcher },
                set: { new in
                    var r = rule
                    if r.name == r.matcher.defaultRuleName || r.name.isEmpty { r.name = new.defaultRuleName }
                    r.matcher = new
                    rule = r
                })
    }

    var body: some View {
        Form {
            Section("Rule") {
                TextField("Name", text: $rule.name, prompt: Text(rule.matcher.defaultRuleName))
                TextField("Mock reason", text: reason, prompt: Text("Optional — e.g. Pro plan user, expired token"))
                Toggle("Enabled", isOn: $rule.isEnabled)
            }
            MatcherSection(matcher: matcherBinding)
            Section("Response") {
                Picker("Source", selection: kind) {
                    Text("Inline").tag(Kind.inline)
                    Text("File").tag(Kind.file)
                }
                .pickerStyle(.segmented)
                if kind.wrappedValue == .inline {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button { if let s = JSONTools.format(inlineText.wrappedValue) { inlineText.wrappedValue = s } } label: {
                                Label("Format JSON", systemImage: "text.alignleft")
                            }
                            .tip("Pretty-print and validate the JSON", Shortcuts.formatJSON)
                            Button { if let s = JSONTools.format(inlineText.wrappedValue, minify: true) { inlineText.wrappedValue = s } } label: {
                                Label("Minify", systemImage: "arrow.down.right.and.arrow.up.left")
                            }
                            Spacer()
                            if let problem = JSONTools.validate(inlineText.wrappedValue) {
                                Label(problem, systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange).lineLimit(1).font(.caption)
                            } else {
                                Label("Valid JSON", systemImage: "checkmark.seal.fill")
                                    .foregroundStyle(.green).font(.caption)
                            }
                        }
                        .controlSize(.small)
                        JSONEditor(text: inlineText)
                            .frame(minHeight: 260)
                            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
                    }
                } else {
                    HStack {
                        TextField("File path", text: filePath, prompt: Text("/path/to/response.json"))
                        Button("Choose…") { chooseFile() }
                        Button { reveal() } label: { Image(systemName: "magnifyingglass") }
                            .help("Reveal in Finder").disabled(filePath.wrappedValue.isEmpty)
                    }
                    Text("The file is re-read on every request, so you can edit it while testing.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    TextField("Status", value: $rule.statusCode, format: .number.grouping(.never))
                        .frame(maxWidth: 120)
                    Stepper("", value: $rule.statusCode, in: 100...599).labelsHidden()
                    Text(HTTPURLResponse.localizedString(forStatusCode: rule.statusCode).capitalized)
                        .foregroundStyle(Theme.status(rule.statusCode))
                }
                TextField("Content-Type", text: contentType, prompt: Text("Auto (from file / JSON)"))
            }
            HeadersSection(headers: $rule.extraHeaders)
            Section("Delay") {
                DelaySlider(title: "Extra delay", value: $rule.delay)
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.formatJSONToken) { _, _ in
            if case .inline = rule.source, let s = JSONTools.format(inlineText.wrappedValue) { inlineText.wrappedValue = s }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { filePath.wrappedValue = url.path }
    }

    private func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: filePath.wrappedValue)])
    }
}

// MARK: - Delay & Throttle

struct DelayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ThrottleCard().padding(16)
            Divider()
            RuleSplit {
                VStack(spacing: 0) {
                    List(selection: $model.selectedDelayRuleID) {
                        ForEach(groupRules(model.filteredDelayRules, \.matcher), id: \.key) { group in
                            Section(isExpanded: model.sectionExpanded("dl:" + group.key)) {
                                ForEach(group.rules) { rule in
                                    RuleRow(name: rule.name,
                                            subtitle: "\(matcherSummary(rule.matcher)) · +\(String(format: "%.1f", rule.delay))s",
                                            icon: "tortoise.fill", color: Theme.delayed,
                                            isOn: model.delayRuleBinding(rule.id).isEnabled)
                                        .tag(rule.id)
                                        .contextMenu { Button("Delete", role: .destructive) { model.deleteDelayRule(rule.id) } }
                                }
                            } header: { RuleGroupLabel(title: group.key, count: group.rules.count) }
                        }
                    }
                    .listStyle(.sidebar)
                    listFooter(add: { model.addDelayRule() },
                               remove: { if let id = model.selectedDelayRuleID { model.deleteDelayRule(id) } },
                               canRemove: model.selectedDelayRuleID != nil)
                }
            } editor: {
                if let id = model.selectedDelayRuleID, model.rules.delays.contains(where: { $0.id == id }) {
                    DelayEditor(rule: model.delayRuleBinding(id)).id(id)
                } else {
                    ContentUnavailableView {
                        Label("Per-request delays", systemImage: "tortoise.fill")
                    } description: {
                        Text("Slow down only the requests you pick, e.g. one endpoint or one host.")
                    } actions: {
                        Button("Add Delay Rule") { model.addDelayRule() }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .searchable(text: $model.ruleSearch, placement: .toolbar, prompt: "Filter rules  (\(Shortcuts.find.display))")
        .navigationTitle("Delay & Throttle")
        .onAppear {
            if model.selectedDelayRuleID == nil { model.selectedDelayRuleID = model.rules.delays.first?.id }
        }
    }
}

struct DelayEditor: View {
    @Binding var rule: DelayRule

    var body: some View {
        Form {
            Section("Rule") {
                TextField("Name", text: $rule.name)
                Toggle("Enabled", isOn: $rule.isEnabled)
            }
            MatcherSection(matcher: $rule.matcher)
            Section("Delay") {
                DelaySlider(title: "Delay", value: $rule.delay)
                DelaySlider(title: "Jitter ±", value: $rule.jitter, range: 0...10)
            }
        }
        .formStyle(.grouped)
    }
}

struct ThrottleCard: View {
    @Environment(AppModel.self) private var model

    private var throttle: ThrottleProfile { model.rules.throttle }
    private var isPreset: Bool { ThrottleProfile.presets.contains(throttle) }

    private var latencyMs: Binding<Double> {
        Binding(get: { throttle.latency * 1000 },
                set: { v in model.updateRules { $0.throttle.latency = max(0, v) / 1000; $0.throttle.name = "Custom" } })
    }
    private var kbps: Binding<String> {
        Binding(get: { throttle.downloadKbps.map(String.init) ?? "" },
                set: { v in model.updateRules { $0.throttle.downloadKbps = Int(v); $0.throttle.name = "Custom" } })
    }

    var body: some View {
        Card(title: "Network Conditioner", icon: "gauge.with.dots.needle.33percent") {
            HStack(spacing: 8) {
                ForEach(ThrottleProfile.presets) { p in
                    Button { model.setThrottle(p) } label: {
                        Text(p.name).font(.callout.weight(.medium))
                            .padding(.vertical, 5).padding(.horizontal, 10)
                            .background(p == throttle ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.primary.opacity(0.06)),
                                        in: Capsule())
                            .foregroundStyle(p == throttle ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            HStack(spacing: 16) {
                HStack {
                    Text("Latency")
                    TextField("ms", value: latencyMs, format: .number.precision(.fractionLength(0)))
                        .frame(width: 70).textFieldStyle(.roundedBorder)
                    Text("ms").foregroundStyle(.secondary)
                }
                HStack {
                    Text("Download")
                    TextField("Unlimited", text: kbps).frame(width: 90).textFieldStyle(.roundedBorder)
                    Text("kbps").foregroundStyle(.secondary)
                }
                if !isPreset { TagBadge(text: "Custom", icon: "slider.horizontal.3", color: .purple) }
                Spacer()
            }
            .font(.callout)
        }
    }
}

// MARK: - List footer (+ / −)

func listFooter(add: @escaping () -> Void, remove: @escaping () -> Void, canRemove: Bool) -> some View {
    HStack(spacing: 4) {
        Button(action: add) { Image(systemName: "plus") }.tip("Add rule", Shortcuts.newRule)
        Button(action: remove) { Image(systemName: "minus") }.disabled(!canRemove).tip("Remove selected rule", Shortcuts.deleteRule)
        Spacer()
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(.bar)
}

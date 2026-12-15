import SwiftUI
import AppKit
import ProximaCore

private enum Col {
    static let method: CGFloat = 64
    static let status: CGFloat = 52
    static let started: CGFloat = 96
    static let size: CGFloat = 72
    static let time: CGFloat = 72
}

struct TrafficView: View {
    @Environment(AppModel.self) private var model
    /// When the user scrolls away from the newest rows, new requests stop being inserted above them.
    @State private var atTop = true
    @State private var frozen: Set<UUID>?

    var body: some View {
        @Bindable var model = model
        let all = model.visibleFlows
        let flows = frozen.map { keep in all.filter { keep.contains($0.id) } } ?? all
        let hiddenNew = all.count - flows.count
        VSplitView {
            VStack(spacing: 0) {
                header
                typeBar
                Divider()
                if flows.isEmpty {
                    emptyState
                } else {
                    ScrollViewReader { reader in
                        List(selection: $model.selectedFlowID) {
                            Color.clear.frame(height: 1)
                                .id("top-anchor")
                                .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                                .onAppear { atTop = true; frozen = nil }
                                .onDisappear {
                                    atTop = false
                                    if model.newestFirst { frozen = Set(all.map(\.id)) }
                                }
                            ForEach(flows) { flow in
                                FlowRow(flow: flow)
                                    .id(flow.id)
                                    .contextMenu { FlowContextMenu(flow: flow) }
                            }
                        }
                        .listStyle(.plain)
                        .onChange(of: model.jumpToLatestToken) { _, _ in
                            frozen = nil
                            withAnimation { reader.scrollTo("top-anchor", anchor: .top) }
                        }
                        .overlay(alignment: .top) {
                            if hiddenNew > 0 {
                                Button {
                                    frozen = nil
                                    withAnimation { reader.scrollTo("top-anchor", anchor: .top) }
                                } label: {
                                    Label("\(hiddenNew) new — jump to latest", systemImage: "arrow.up")
                                        .font(.callout.weight(.medium))
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(.regularMaterial, in: Capsule())
                                        .overlay(Capsule().strokeBorder(.separator))
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 8)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 200)

            if let flow = model.selectedFlow {
                FlowDetailView(flow: flow)
                    .frame(minHeight: 240, idealHeight: 340)
            }
        }
        .onChange(of: model.searchText) { _, _ in frozen = nil }
        .onChange(of: model.searchScope) { _, _ in frozen = nil }
        .onChange(of: model.quickFilter) { _, _ in frozen = nil }
        .onChange(of: model.typeFilter) { _, _ in frozen = nil }
        .onChange(of: model.sidebar) { _, _ in frozen = nil; atTop = true }
        .navigationTitle(title)
        .navigationSubtitle("\(all.count) requests")
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search URL, headers, request or response  (\(Shortcuts.find.display))")
        .searchScopes($model.searchScope) {
            ForEach(SearchScope.allCases) { Text($0.rawValue).tag($0) }
        }
        .toolbar {
            ToolbarItemGroup {
                Button {
                    model.isRecording.toggle()
                } label: {
                    Label(model.isRecording ? "Pause" : "Record",
                          systemImage: model.isRecording ? "pause.fill" : "record.circle")
                        .foregroundStyle(model.isRecording ? Color.secondary : Color.red)
                }
                .tip(model.isRecording ? "Pause recording" : "Resume recording", Shortcuts.pause)

                Menu {
                    Picker("Show", selection: $model.quickFilter) {
                        ForEach(QuickFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Newest first", isOn: $model.newestFirst)
                } label: {
                    Label("Filter", systemImage: model.quickFilter == .all
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .help("Filter and sort  (\(Shortcuts.errorsOnly.display) errors only · \(Shortcuts.newestFirst.display) newest first)")

                Button(role: .destructive) {
                    model.clear()
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .tip(model.clearScopeTitle, Shortcuts.clear)
            }
        }
    }

    private var typeBar: some View {
        let counts = model.typeCounts
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(ResourceType.allCases) { type in
                    let n = counts[type] ?? 0
                    let selected = model.typeFilter == type
                    if type == .all || n > 0 || selected {
                        Button {
                            model.typeFilter = type
                        } label: {
                            HStack(spacing: 4) {
                                Text(type.rawValue)
                                Text("\(n)").foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                            }
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(selected ? Color.accentColor : Color.primary.opacity(0.08), in: Capsule())
                            .foregroundStyle(selected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .tip("Show \(type.rawValue) requests", Shortcuts.typeFilter(ResourceType.allCases.firstIndex(of: type) ?? 0))
                    }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 6)
        }
        .background(.bar)
    }

    private var title: String {
        if case .domain(let h) = model.sidebar { return h }
        if case .app(let k) = model.sidebar { return k.app }
        return "All Traffic"
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Method").frame(width: Col.method, alignment: .leading)
            Text("Status").frame(width: Col.status, alignment: .leading)
            Text("URL").frame(maxWidth: .infinity, alignment: .leading)
            Text("Started").frame(width: Col.started, alignment: .trailing)
            Text("Size").frame(width: Col.size, alignment: .trailing)
            Text("Duration").frame(width: Col.time, alignment: .trailing)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(.bar)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.rules.includeHosts.isEmpty {
            ContentUnavailableView {
                Label("Choose what to proxy", systemImage: "scope")
            } description: {
                Text("Proxima only inspects the domains you add. Everything else passes through untouched, so nothing else on your Mac breaks.")
            } actions: {
                Button("Add Domains") { model.sidebar = .proxied }
                    .buttonStyle(.borderedProminent)
            }
        } else if model.order.isEmpty {
            ContentUnavailableView {
                Label("Waiting for traffic", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text(model.status.isRunning
                     ? "Proxy is listening on port \(model.status.port). Point a simulator or device at it — see Setup."
                     : "Start the proxy to begin capturing requests.")
            } actions: {
                if model.status.isRunning {
                    Button("Open Setup") { model.sidebar = .setup }
                } else {
                    Button("Start Proxy") { Task { await model.startProxy() } }
                }
            }
        } else {
            ContentUnavailableView.search(text: model.searchText)
        }
    }
}

struct FlowRow: View {
    let flow: Flow
    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    var body: some View {
        HStack(spacing: 10) {
            MethodBadge(method: flow.method).frame(width: Col.method, alignment: .leading)
            StatusPill(flow: flow).frame(width: Col.status, alignment: .leading)
            HStack(spacing: 6) {
                if flow.scheme == "https" {
                    Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                if let app = flow.client?.app {
                    Text(app).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Text(flow.host).fontWeight(.medium).lineLimit(1)
                Text(flow.path + (flow.query.map { "?\($0)" } ?? ""))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if flow.appliedMapLocalRuleName != nil {
                    TagBadge(text: "Local", icon: "doc.on.doc.fill", color: Theme.local)
                }
                if flow.appliedDelay > 0 {
                    TagBadge(text: "Delayed", icon: "tortoise.fill", color: Theme.delayed)
                }
                if flow.isWebSocket {
                    TagBadge(text: "WebSocket", icon: "arrow.left.arrow.right.circle.fill", color: .mint)
                }
                if flow.isTunnelOnly {
                    TagBadge(text: "Tunnel", icon: "arrow.left.arrow.right", color: .gray)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Self.clock.string(from: flow.startedAt))
                .frame(width: Col.started, alignment: .trailing).foregroundStyle(.secondary)
            Text(Fmt.bytes(flow.responseSize))
                .frame(width: Col.size, alignment: .trailing).foregroundStyle(.secondary)
            Text(Fmt.duration(flow.duration))
                .frame(width: Col.time, alignment: .trailing).foregroundStyle(.secondary)
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(.vertical, 2)
    }
}

struct FlowContextMenu: View {
    @Environment(AppModel.self) private var model
    let flow: Flow

    var body: some View {
        if flow.canRetry {
            Button { model.retry(flow) } label: { Label("Retry", systemImage: "arrow.clockwise") }.shortcut(Shortcuts.retry)
            Button { model.beginEditAndRetry(flow) } label: { Label("Edit & Retry…", systemImage: "square.and.pencil") }
                .shortcut(Shortcuts.editRetry)
            Divider()
        }
        Button("Copy URL") { copy(flow.url) }.shortcut(Shortcuts.copyURL)
        Button("Copy cURL") { copy(flow.curlCommand) }.shortcut(Shortcuts.copyCurl)
        Divider()
        Button {
            model.mapLocal(from: flow)
        } label: {
            Label("Map Local from this response", systemImage: "doc.on.doc")
        }
        .shortcut(Shortcuts.mapLocalFromRequest)
        .disabled(flow.state != .completed)
        Button {
            model.delayHost(of: flow)
        } label: {
            Label("Delay \(flow.host)", systemImage: "tortoise")
        }
        .shortcut(Shortcuts.delayDomain)
        Divider()
        if model.domainMode(of: flow.host) == .tunnel {
            Button { model.setDomainMode(flow.host, .inspect) } label: {
                Label("Inspect \(flow.host) (decrypt)", systemImage: "lock.fill")
            }
        } else {
            Button { model.setDomainMode(flow.host, .tunnel) } label: {
                Label("Don’t decrypt \(flow.host) (SSL bypass)", systemImage: "lock.open")
            }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

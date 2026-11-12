import SwiftUI
import ProximaCore

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            switch model.sidebar ?? .all {
            case .all, .domain, .app: TrafficView()
            case .discovered: DiscoveredView()
            case .insights: InsightsView()
            case .mapLocal: MapLocalView()
            case .delay: DelayView()
            case .setup: SetupView()
            case .proxied: ProxiedDomainsView()
            }
        }
        .onChange(of: model.sidebar) { _, _ in model.ruleSearch = ""; model.domainSearch = "" }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ThrottleMenu()
                ProxyToggleButton()
            }
        }
        .sheet(item: Binding(get: { model.replayDraft }, set: { model.replayDraft = $0 })) { draft in
            ReplayEditorView(draft: draft)
        }
        .alert("Proxima", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebar) {
            Section("Proxima", isExpanded: model.sectionExpanded("Proxima")) {
                SidebarLabel(title: "Proxied Domains", icon: "scope", color: .pink)
                    .badge(model.rules.includeHosts.count)
                    .tip("Proxied Domains", Shortcuts.goDomains)
                    .tag(SidebarItem.proxied)
                SidebarLabel(title: "Map Local", icon: "doc.on.doc.fill", color: .green)
                    .badge(model.rules.mapLocal.filter(\.isEnabled).count)
                    .tip("Map Local", Shortcuts.goMapLocal)
                    .tag(SidebarItem.mapLocal)
                SidebarLabel(title: "Delay & Throttle", icon: "tortoise.fill", color: .orange)
                    .badge(model.rules.delays.filter(\.isEnabled).count)
                    .tip("Delay & Throttle", Shortcuts.goDelay)
                    .tag(SidebarItem.delay)
                SidebarLabel(title: "Insights", icon: "sparkles", color: .yellow)
                    .tip("Insights & tips", Shortcuts.goInsights)
                    .tag(SidebarItem.insights)
                SidebarLabel(title: "Setup", icon: "qrcode", color: .purple)
                    .tip("Setup", Shortcuts.goSetup)
                    .tag(SidebarItem.setup)
            }
            Section("Traffic", isExpanded: model.sectionExpanded("Traffic")) {
                SidebarLabel(title: "All Traffic", icon: "waveform.path.ecg", color: .blue)
                    .badge(model.order.count)
                    .tip("All traffic", Shortcuts.goTraffic)
                    .tag(SidebarItem.all)
                SidebarLabel(title: "Discovered", icon: "eye", color: .orange)
                    .badge(model.discoveredHosts().count)
                    .tip("Discovered domains", Shortcuts.goDiscovered)
                    .tag(SidebarItem.discovered)
            }
            ForEach(model.appGroups, id: \.title) { g in
                Section(g.title, isExpanded: model.sectionExpanded(g.title)) {
                    ForEach(g.apps, id: \.key) { a in
                        SidebarLabel(title: a.key.app,
                                     icon: g.kind == .mac ? "macwindow" : "iphone",
                                     color: g.kind == .mac ? .indigo : .mint)
                            .badge(a.count)
                            .tag(SidebarItem.app(a.key))
                            .contextMenu {
                                Button("Delay this app…") { model.delayApp(a.key) }
                            }
                    }
                }
            }
            Section("Domains", isExpanded: model.sectionExpanded("Domains")) {
                ForEach(model.domains, id: \.host) { d in
                    SidebarLabel(title: d.host, icon: "globe", color: .teal)
                        .badge(d.count)
                        .tag(SidebarItem.domain(d.host))
                        .contextMenu {
                            Button("Delay this domain…") { model.delayDomain(d.host) }
                            Divider()
                            if model.domainMode(of: d.host) == .tunnel {
                                Button("Inspect (decrypt)") { model.setDomainMode(d.host, .inspect) }
                            } else {
                                Button("Tunnel only (SSL bypass)") { model.setDomainMode(d.host, .tunnel) }
                            }
                            Button("Stop proxying", role: .destructive) { model.removeProxiedHost(d.host) }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 8) {
                Circle().fill(model.status.isRunning ? Color.green : Color.red).frame(width: 8, height: 8)
                Text(model.status.isRunning ? "Listening on :\(String(model.status.port))" : "Proxy stopped")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.bar)
        }
    }
}

struct SidebarLabel: View {
    let title: String
    let icon: String
    let color: Color
    var body: some View {
        Label {
            Text(title).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
    }
}

// MARK: - Toolbar items

struct ThrottleMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.rules.throttle
        let active = current != .none
        Menu {
            ForEach(ThrottleProfile.presets) { p in
                Button {
                    model.setThrottle(p)
                } label: {
                    if p == current { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
            Divider()
            Button("Custom…") { model.sidebar = .delay }
        } label: {
            Label(active ? current.name : "Network", systemImage: "tortoise.fill")
                .foregroundStyle(active ? Color.orange : Color.secondary)
        }
        .help("Simulate a slow network  (\(Shortcuts.throttle(0).display) … 4 to switch)")
    }
}

struct ProxyToggleButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            Task { await model.toggleProxy() }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(model.status.isRunning ? Color.green : Color.red).frame(width: 8, height: 8)
                Text(model.status.isRunning ? ":\(String(model.status.port))" : "Stopped")
            }
        }
        .tip(model.status.isRunning ? "Stop proxy" : "Start proxy", Shortcuts.toggleProxy)
    }
}

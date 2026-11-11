import SwiftUI
import AppKit
import ProximaCore

/// Every other domain passing through the proxy that is NOT being decrypted — pick the ones worth proxying.
struct DiscoveredView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""

    var body: some View {
        let hosts = model.discoveredHosts(matching: search)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "eye").foregroundStyle(.secondary)
                Text("Domains your apps are talking to that Proxima isn't inspecting. Click Proxy to start capturing one (reconnect the app if it keeps an open connection).")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.bar)
            Divider()
            if hosts.isEmpty {
                ContentUnavailableView {
                    Label("Nothing discovered yet", systemImage: "eye")
                } description: {
                    Text(model.status.isRunning
                         ? "Use an app or simulator that goes through the proxy — other domains will show up here."
                         : "Start the proxy first.")
                }
            } else {
                List(hosts) { d in
                    HStack(spacing: 12) {
                        Image(systemName: "globe").foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.host).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            if !d.apps.isEmpty {
                                Text(d.apps.sorted { $0.value > $1.value }.prefix(4).map(\.key).joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("\(d.count)×").monospacedDigit().foregroundStyle(.secondary)
                        Text(d.lastSeen, style: .relative).font(.caption).foregroundStyle(.tertiary)
                            .frame(width: 90, alignment: .trailing)
                        Button("Proxy") { model.addProxiedHost(d.host) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                    .padding(.vertical, 3)
                    .contextMenu {
                        Button("Proxy \(d.host)") { model.addProxiedHost(d.host) }
                        Button("Proxy \(d.host) — tunnel only (SSL bypass)") { model.addProxiedHost(d.host, mode: .tunnel) }
                        if let wild = wildcard(d.host) {
                            Button("Proxy \(wild)") { model.addProxiedHost(wild) }
                        }
                        Divider()
                        Button("Copy host") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(d.host, forType: .string)
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Discovered")
        .navigationSubtitle("\(hosts.count) other domains")
        .searchable(text: $search, placement: .toolbar, prompt: "Filter domains or apps  (\(Shortcuts.find.display))")
        .toolbar {
            ToolbarItem {
                Button(role: .destructive) { model.discovered = [:] } label: { Label("Clear", systemImage: "trash") }
                    .help("Clear discovered domains")
            }
        }
    }

    /// "api.foo.example.com" -> "*.example.com"
    private func wildcard(_ host: String) -> String? {
        let parts = host.split(separator: ".")
        guard parts.count >= 3, host.rangeOfCharacter(from: .letters) != nil else { return nil }
        return "*." + parts.dropFirst().joined(separator: ".")
    }
}

import SwiftUI
import ProximaCore

/// The allow-list: the only hosts Proxima decrypts and records. Everything else is tunnelled untouched.
struct ProxiedDomainsView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var tab: AppModel.DomainMode = .inspect

    private var all: [(host: String, mode: AppModel.DomainMode)] { model.domainEntries }

    var body: some View {
        @Bindable var model = model
        let entries = all
        let counts = Dictionary(grouping: entries, by: \.mode).mapValues(\.count)
        let shown = entries.filter { $0.mode == tab }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("", selection: $tab) {
                    ForEach(AppModel.DomainMode.allCases) { m in
                        Text("\(m.rawValue)  \(counts[m] ?? 0)").tag(m)
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
                Text(tab == .inspect
                     ? "Decrypted and fully visible in Traffic (headers, bodies, Map Local, delay). Wildcards like *.example.com work."
                     : "Listed in Traffic but never decrypted — use for apps that pin certificates. Map Local and delay can't apply here.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    TextField(tab == .inspect ? "Add a domain to inspect — example.com or *.example.com"
                                              : "Add a domain to tunnel — example.com or *.example.com", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
            Divider()
            if shown.isEmpty {
                ContentUnavailableView(model.domainSearch.isEmpty ? "No \(tab.rawValue.lowercased()) domains" : "No domain matches the filter",
                                       systemImage: tab == .inspect ? "globe" : "lock.open",
                                       description: Text(model.domainSearch.isEmpty ? "Add one above, or right-click a host in Discovered or Traffic." : ""))
            } else {
                List {
                    ForEach(shown, id: \.host) { entry in row(entry.host, entry.mode) }
                }
                .listStyle(.inset)
            }
        }
        .searchable(text: $model.domainSearch, placement: .toolbar, prompt: "Filter domains  (\(Shortcuts.find.display))")
        .navigationTitle("Proxied Domains")
    }

    private func row(_ host: String, _ mode: AppModel.DomainMode) -> some View {
        let other: AppModel.DomainMode = mode == .inspect ? .tunnel : .inspect
        return HStack(spacing: 10) {
            Image(systemName: mode == .inspect ? "globe" : "lock.open.fill")
                .foregroundStyle(mode == .inspect ? Color.teal : Color.purple)
                .frame(width: 20)
            Text(host).fontWeight(.medium).textSelection(.enabled)
            Spacer()
            Button("Move to \(other.rawValue)") { model.setDomainMode(host, other) }
                .buttonStyle(.borderless).foregroundStyle(.secondary).font(.caption)
            Button { model.removeProxiedHost(host) } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("Remove \(host)")
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("Move to \(other.rawValue)") { model.setDomainMode(host, other) }
            Divider()
            Button("Copy domain") { model.copyToPasteboard(host) }
            Button("Remove", role: .destructive) { model.removeProxiedHost(host) }
        }
    }

    private func add() {
        model.addProxiedHost(draft, mode: tab)
        draft = ""
    }
}

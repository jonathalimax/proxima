import SwiftUI
import ProximaCore

/// The allow-list: the only hosts Proxima decrypts and records. Everything else is tunnelled untouched.
struct ProxiedDomainsView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card(title: "Proxied Domains", icon: "scope") {
                    Text("Only these domains are decrypted and shown in Traffic. All other connections pass straight through, untouched — your other apps, browsers and tools keep working normally.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        TextField("example.com or *.example.com", text: $draft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(add)
                        Button("Add", action: add)
                            .buttonStyle(.borderedProminent)
                            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if model.rules.includeHosts.isEmpty {
                        Label("Nothing is being intercepted yet. Add your site or API host above.", systemImage: "info.circle")
                            .font(.callout).foregroundStyle(.orange)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(model.rules.includeHosts, id: \.self) { host in
                                HStack {
                                    Image(systemName: "globe").foregroundStyle(.teal)
                                    Text(host).fontWeight(.medium)
                                    Spacer()
                                    Button { model.removeProxiedHost(host) } label: {
                                        Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Stop proxying \(host)")
                                }
                                .padding(.vertical, 8)
                                Divider()
                            }
                        }
                    }
                }
                Text("Tip: browsers like Firefox/Zen keep their own certificate store and won't trust the Proxima CA — use Safari/Chrome, or import ProximaCA.pem in the browser's certificate settings. Apps that pin certificates must not be on this list.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Proxied Domains")
    }

    private func add() {
        model.addProxiedHost(draft)
        draft = ""
    }
}

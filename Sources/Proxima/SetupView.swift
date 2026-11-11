import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
import ProximaCore

struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(spacing: 16) {
                statusCard
                certificateCard
                mcpCard
                HStack(alignment: .top, spacing: 16) {
                    simulatorCard
                    deviceCard
                }
            }
            .padding(20)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Setup")
        .onAppear { model.refreshSetupState() }
    }

    // MARK: MCP

    private var mcpCard: some View {
        let url = "http://127.0.0.1:\(MCPServer.port)/mcp"
        let cmd = "claude mcp add --transport http proxima \(url)"
        let json = "{\n  \"mcpServers\": {\n    \"proxima\": { \"type\": \"http\", \"url\": \"\(url)\" }\n  }\n}"
        return Card(title: "Connect an AI agent (MCP)", icon: "sparkles") {
            Text("Proxima runs an MCP server while the app is open, so Claude Code or any MCP client can read traffic, add Map Local / delay rules and manage domains. Local only (127.0.0.1): works with Claude Code and Claude Desktop, but not claude.ai web connectors, which connect from Anthropic's servers.")
                .font(.callout).foregroundStyle(.secondary)
            mcpRow("Endpoint", url)
            mcpRow("Claude Code", cmd)
            DisclosureGroup("Other clients (JSON config)") {
                mcpRow("mcp.json", json)
            }
            .font(.callout)
        }
    }

    private func mcpRow(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top) {
                Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { model.copyToPasteboard(text) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Copy")
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
        }
    }

    // MARK: Status

    private var statusCard: some View {
        @Bindable var model = model
        return Card {
            HStack(spacing: 16) {
                ZStack {
                    Circle().fill((model.status.isRunning ? Color.green : Color.red).opacity(0.18)).frame(width: 54, height: 54)
                    Image(systemName: model.status.isRunning ? "bolt.horizontal.fill" : "power")
                        .font(.title2).foregroundStyle(model.status.isRunning ? Color.green : Color.red)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.status.isRunning ? "Proxy running" : "Proxy stopped").font(.title3.weight(.semibold))
                    Text(model.status.isRunning
                         ? "Listening on all interfaces, port \(String(model.status.port))"
                         : "Start the proxy to capture traffic")
                        .foregroundStyle(.secondary)
                    if let e = model.status.lastError { Text(e).font(.caption).foregroundStyle(.red) }
                }
                Spacer()
                HStack {
                    Text("Port")
                    TextField("Port", value: $model.port, format: .number.grouping(.never))
                        .frame(width: 70).textFieldStyle(.roundedBorder)
                        .disabled(model.status.isRunning)
                }
                Button {
                    Task { await model.toggleProxy() }
                } label: {
                    Text(model.status.isRunning ? "Stop" : "Start").frame(width: 60)
                }
                .buttonStyle(.borderedProminent)
                .tint(model.status.isRunning ? .red : .accentColor)
                .controlSize(.large)
            }
        }
    }

    // MARK: Certificate

    private var certificateCard: some View {
        Card(title: "Root Certificate", icon: "checkmark.seal.fill") {
            HStack(spacing: 10) {
                TagBadge(text: model.caTrusted ? "Trusted on this Mac" : "Not trusted yet",
                         icon: model.caTrusted ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
                         color: model.caTrusted ? .green : .orange)
                Text("HTTPS traffic can only be decrypted once the Proxima CA is trusted.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button { model.trustCertificate() } label: { Label("Trust in Keychain", systemImage: "key.fill") }
                    .disabled(model.caTrusted)
                Button { model.installOnSimulators() } label: { Label("Install on Booted Simulators", systemImage: "iphone.gen3") }
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([CertificateAuthority.shared.caCertificatePEMURL])
                } label: { Label("Reveal CA File", systemImage: "folder") }
                Spacer()
            }
            if !model.setupLog.isEmpty {
                ScrollView {
                    Text(model.setupLog).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 90).padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: Simulator

    private var simulatorCard: some View {
        Card(title: "iOS Simulator", icon: "iphone.gen3") {
            Toggle(isOn: Binding(get: { model.systemProxyOn }, set: { model.setSystemProxy($0) })) {
                VStack(alignment: .leading) {
                    Text("Use as macOS system proxy").fontWeight(.medium)
                    Text("Simulators follow the Mac's proxy settings. Needs admin approval; turned off when you quit.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(!model.status.isRunning)
            Divider()
            steps([
                "Turn on the system proxy above.",
                "Click “Trust in Keychain”, then “Install on Booted Simulators”.",
                "Restart the app you are testing — requests appear instantly.",
            ])
        }
    }

    // MARK: Device

    private var deviceCard: some View {
        Card(title: "Physical Device", icon: "iphone") {
            if model.lanAddresses.isEmpty {
                Text("No network address found. Connect this Mac to Wi-Fi.").foregroundStyle(.secondary)
            } else {
                let ip = model.selectedLAN ?? model.lanAddresses[0]
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.lanAddresses, id: \.self) { addr in
                            HStack {
                                Image(systemName: addr == ip ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(addr == ip ? Color.accentColor : .secondary)
                                Text("\(addr):\(String(model.status.port))")
                                    .font(.system(.body, design: .monospaced))
                                Button { copy("\(addr):\(String(model.status.port))") } label: { Image(systemName: "doc.on.doc") }
                                    .buttonStyle(.borderless).help("Copy")
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { model.selectedLAN = addr }
                        }
                        Text("Scan to download the certificate").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let qr = Self.qrImage("http://\(ip):\(String(model.status.port))/cert") {
                        Image(nsImage: qr).interpolation(.none).resizable()
                            .frame(width: 112, height: 112)
                            .padding(6).background(.white, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            Divider()
            steps([
                "Join the same Wi-Fi as this Mac.",
                "Settings → Wi-Fi → (i) → Configure Proxy → Manual: server = address above, port = \(String(model.status.port)).",
                "Open the QR link in Safari and allow the profile download.",
                "Settings → General → VPN & Device Management → install “Proxima CA”.",
                "Settings → General → About → Certificate Trust Settings → enable Proxima CA.",
            ])
        }
    }

    // MARK: Helpers

    private func steps(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, text in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(i + 1)")
                        .font(.caption.weight(.bold)).foregroundStyle(.white)
                        .frame(width: 18, height: 18).background(Theme.accent, in: Circle())
                    Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    static func qrImage(_ string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Wrapping row of removable chips.
struct FlowTags: View {
    let items: [String]
    let onRemove: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { item in
                HStack(spacing: 6) {
                    Text(item).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                    Button { onRemove(item) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4).padding(.horizontal, 8)
                .background(Color.primary.opacity(0.07), in: Capsule())
            }
        }
    }
}

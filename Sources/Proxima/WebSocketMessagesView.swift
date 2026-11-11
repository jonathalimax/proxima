import SwiftUI
import AppKit
import ProximaCore

/// Proxyman-style list of every message on a WebSocket, with the payload of the selected one.
struct WebSocketMessagesView: View {
    let flow: Flow
    @Environment(AppModel.self) private var model

    private enum Dir: String, CaseIterable { case all = "All", sent = "Sent", received = "Received" }
    @State private var dir: Dir = .all
    @State private var search = ""
    @State private var selected: UUID?
    /// True while the newest message is in view; the list only auto-scrolls then.
    @State private var atBottom = true
    /// Message count when the user scrolled away, to show how many arrived since.
    @State private var seenCount = 0

    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    var body: some View {
        let all = model.wsMessages[flow.id] ?? []
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let msgs = all.filter { m in
            (dir == .all || (dir == .sent) == (m.direction == .sent))
                && (q.isEmpty || (m.text ?? "").lowercased().contains(q) || m.kind.rawValue.contains(q))
        }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $dir) { ForEach(Dir.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 230)
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search messages", text: $search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                .frame(maxWidth: 240)
                Spacer()
                Text("\(msgs.count) of \(all.count) messages").font(.caption).foregroundStyle(.secondary)
                Button { model.wsMessages[flow.id] = nil; selected = nil } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Clear messages")
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            if all.isEmpty {
                ContentUnavailableView {
                    Label(flow.state == .completed ? "No messages" : "Waiting for messages", systemImage: "arrow.left.arrow.right")
                } description: {
                    Text(flow.statusCode == 101
                         ? "Messages sent and received on this WebSocket will appear here."
                         : "The server did not upgrade the connection (status \(flow.statusCode.map(String.init) ?? "—")).")
                }
            } else {
                HSplitView {
                    ScrollViewReader { reader in
                        List(selection: $selected) {
                            ForEach(msgs) { m in row(m).id(m.id) }
                            Color.clear.frame(height: 1)
                                .id("bottom-anchor")
                                .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                                .onAppear { atBottom = true; seenCount = all.count }
                                .onDisappear { atBottom = false; seenCount = all.count }
                        }
                        .listStyle(.plain)
                        .onChange(of: all.count) { _, _ in
                            // Follow the newest message only while the user is at the bottom and not inspecting one.
                            if atBottom, selected == nil { reader.scrollTo("bottom-anchor", anchor: .bottom) }
                        }
                        .overlay(alignment: .bottom) {
                            let fresh = max(0, all.count - seenCount)
                            if !atBottom || (selected != nil && fresh > 0) {
                                Button {
                                    selected = nil; seenCount = all.count
                                    withAnimation { reader.scrollTo("bottom-anchor", anchor: .bottom) }
                                } label: {
                                    Label(fresh > 0 ? "\(fresh) new — jump to latest" : "Jump to latest", systemImage: "arrow.down")
                                        .font(.callout.weight(.medium))
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(.regularMaterial, in: Capsule())
                                }
                                .buttonStyle(.plain).padding(.bottom, 8)
                            }
                        }
                        .onChange(of: selected) { _, new in if new != nil { seenCount = all.count } }
                    }
                    .frame(minWidth: 380, idealWidth: 520)
                    payload(all.first { $0.id == selected })
                        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func row(_ m: WSMessage) -> some View {
        HStack(spacing: 8) {
            Image(systemName: m.direction == .sent ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(m.direction == .sent ? Color.green : Color.blue)
            Text(Self.clock.string(from: m.time)).foregroundStyle(.secondary)
            Text(m.kind.rawValue.uppercased())
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(kindColor(m.kind).opacity(0.18), in: Capsule())
                .foregroundStyle(kindColor(m.kind))
            Text(preview(m)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 6)
            Text(Fmt.bytes(m.size)).foregroundStyle(.secondary)
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func payload(_ m: WSMessage?) -> some View {
        if let m {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: m.direction == .sent ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                        .foregroundStyle(m.direction == .sent ? Color.green : Color.blue)
                    Text(m.direction == .sent ? "Sent to server" : "Received from server").fontWeight(.medium)
                    Spacer()
                    Text("\(m.kind.rawValue) · \(Fmt.bytes(m.size))").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                if let c = m.closeInfo {
                    ContentUnavailableView("Connection closed", systemImage: "xmark.circle",
                                           description: Text("Code \(c.code)\(c.reason.isEmpty ? "" : " — \(c.reason)")"))
                } else {
                    BodyView(data: m.data, contentType: nil, identity: m.id.uuidString)
                }
            }
        } else {
            ContentUnavailableView("Select a message", systemImage: "text.bubble")
        }
    }

    private func preview(_ m: WSMessage) -> String {
        if let c = m.closeInfo { return "Close \(c.code) \(c.reason)" }
        switch m.kind {
        case .ping, .pong: return m.size == 0 ? "—" : "\(m.size) bytes"
        case .binary: return m.data.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " ") + (m.size > 24 ? " …" : "")
        case .text, .close:
            return (m.text ?? "").replacingOccurrences(of: "\n", with: " ").prefix(200).description
        }
    }

    private func kindColor(_ k: WSMessage.Kind) -> Color {
        switch k { case .text: return .teal; case .binary: return .orange; case .ping, .pong: return .gray; case .close: return .red }
    }
}

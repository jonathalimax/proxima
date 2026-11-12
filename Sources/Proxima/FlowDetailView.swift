import SwiftUI
import AppKit
import ProximaCore

extension Flow {
    var curlCommand: String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let skipped: Set<String> = ["host", "content-length", "connection", "proxy-connection"]
        var parts = ["curl", "-X", method, q(url)]
        for h in requestHeaders where !skipped.contains(h.name.lowercased()) {
            parts += ["-H", q("\(h.name): \(h.value)")]
        }
        if !requestBody.isEmpty, let s = String(data: requestBody, encoding: .utf8) {
            parts += ["--data-raw", q(s)]
        }
        return parts.joined(separator: " ")
    }
}

struct FlowDetailView: View {
    @Environment(AppModel.self) private var model
    let flow: Flow
    @State private var tab: Tab = .response
    @State private var part: Part = .body

    enum Tab: String, CaseIterable { case messages = "Messages", request = "Request", response = "Response", timing = "Timing" }
    enum Part: String, CaseIterable { case headers = "Headers", body = "Body" }

    var body: some View {
        VStack(spacing: 0) {
            summary
            Divider()
            HStack {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases.filter { flow.isWebSocket || $0 != .messages }, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: flow.isWebSocket ? 340 : 260)
                if tab != .timing && tab != .messages {
                    Picker("", selection: $part) {
                        ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            content
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { if flow.isWebSocket { tab = .messages } }
        .onChange(of: flow.id) { _, _ in tab = flow.isWebSocket ? .messages : (tab == .messages ? .response : tab) }
    }

    private var summary: some View {
        HStack(spacing: 10) {
            MethodBadge(method: flow.method)
            StatusPill(flow: flow)
            Text(flow.url)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer()
            if let name = flow.appliedMapLocalRuleName {
                TagBadge(text: "Local: \(name)", icon: "doc.on.doc.fill", color: Theme.local)
            }
            if flow.appliedDelay > 0 {
                TagBadge(text: "+\(Fmt.duration(flow.appliedDelay))", icon: "tortoise.fill", color: Theme.delayed)
            }
            if flow.canRetry {
                Button { model.retry(flow) } label: { Label("Retry", systemImage: "arrow.clockwise") }
                    .buttonStyle(.bordered).controlSize(.small).tip("Send this request again", Shortcuts.retry)
                Button { model.beginEditAndRetry(flow) } label: { Label("Edit & Retry", systemImage: "square.and.pencil") }
                    .buttonStyle(.bordered).controlSize(.small).tip("Change the request, then send it", Shortcuts.editRetry)
            }
            Button { copy(flow.url) } label: { Image(systemName: "link") }
                .buttonStyle(.borderless).help("Copy URL")
            Button { copy(flow.curlCommand) } label: { Image(systemName: "terminal") }
                .buttonStyle(.borderless).help("Copy cURL")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .messages:
            WebSocketMessagesView(flow: flow)
        case .request:
            if part == .headers {
                HeadersView(headers: flow.requestHeaders, query: flow.query)
            } else {
                BodyView(data: flow.requestBody, contentType: flow.requestHeader("Content-Type"), identity: "\(flow.id)-req")
            }
        case .response:
            if flow.state == .failed {
                ContentUnavailableView("Request failed", systemImage: "exclamationmark.triangle.fill",
                                       description: Text(flow.errorMessage ?? "Unknown error"))
            } else if flow.state == .pending && flow.statusCode == nil {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Waiting for response…").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if part == .headers {
                HeadersView(headers: flow.responseHeaders, query: nil)
            } else {
                BodyView(data: flow.responseBody, contentType: flow.contentType, identity: "\(flow.id)-res")
            }
        case .timing:
            TimingView(flow: flow)
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

struct HeadersView: View {
    let headers: [HTTPHeader]
    let query: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let query, !query.isEmpty {
                    group("Query Parameters", rows: queryItems(query))
                }
                if headers.isEmpty {
                    Text("No headers").foregroundStyle(.secondary)
                } else {
                    group("Headers", rows: headers.map { ($0.name, $0.value) })
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func queryItems(_ q: String) -> [(String, String)] {
        q.split(separator: "&").map { pair in
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
            let v = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
            return (k, v)
        }
    }

    private func group(_ title: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 12) {
                    Text(row.0)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accentStart)
                        .frame(width: 190, alignment: .trailing)
                    Text(row.1)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .textSelection(.enabled)
            }
        }
    }
}

struct TimingView: View {
    let flow: Flow

    var body: some View {
        ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                row("Started", Fmt.clock.string(from: flow.startedAt))
                row("Total duration", Fmt.duration(flow.duration))
                row("Injected delay", flow.appliedDelay > 0 ? Fmt.duration(flow.appliedDelay) : "None")
                row("Served by", flow.appliedMapLocalRuleName.map { "Map Local — \($0)" } ?? "Upstream server")
                row("Request size", Fmt.bytes(flow.requestBody.count))
                row("Response size", Fmt.bytes(flow.responseSize))
                row("Content type", flow.contentType ?? "—")
                if flow.isTunnelOnly { row("HTTPS", "Tunnelled, not decrypted (SSL bypass)") }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(v).textSelection(.enabled)
        }
    }
}

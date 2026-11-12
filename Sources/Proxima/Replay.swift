import SwiftUI
import Security
import ProximaCore

// MARK: - Request to send

/// A request to (re)send through Proxima, so it is recorded and Map Local / Delay / Throttle rules apply to it.
struct ReplayRequest {
    var method: String
    var url: URL
    var headers: [HTTPHeader]
    var body: Data

    /// Headers the URL loader sets itself or that only make sense for one hop.
    private static let skipped: Set<String> = ["host", "content-length", "connection", "proxy-connection", "keep-alive",
                                               "transfer-encoding", "te", "trailer", "upgrade", ProxyServer.replayHeader.lowercased()]

    var urlRequest: URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.httpShouldHandleCookies = false
        r.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        r.timeoutInterval = 60
        for h in headers where !Self.skipped.contains(h.name.lowercased()) { r.addValue(h.value, forHTTPHeaderField: h.name) }
        r.setValue("1", forHTTPHeaderField: ProxyServer.replayHeader)
        if !body.isEmpty { r.httpBody = body }
        return r
    }
}

extension Flow {
    /// WebSockets, un-decrypted tunnels and failed CONNECTs have no request that can be sent again.
    var canRetry: Bool { !isWebSocket && !isTunnelOnly && method != "CONNECT" && !host.isEmpty }
}

// MARK: - Editable draft

struct ReplayDraft: Identifiable {
    let id = UUID()
    var method: String
    var url: String
    var headers: String          // one "Name: value" per line
    var body: String
    /// Non-UTF-8 bodies can't be edited as text; they are sent unchanged.
    var binaryBody: Data?

    init(flow: Flow) {
        method = flow.method
        url = flow.url
        headers = flow.requestHeaders.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
        if let text = String(data: flow.requestBody, encoding: .utf8) { body = text; binaryBody = nil }
        else { body = ""; binaryBody = flow.requestBody }
    }

    /// Nil plus a message when the URL or method can't be sent.
    func request() -> (ReplayRequest?, String?) {
        let m = method.trimmingCharacters(in: .whitespaces).uppercased()
        guard !m.isEmpty, m.allSatisfy({ $0.isLetter }) else { return (nil, "Enter an HTTP method, for example GET or POST.") }
        guard let u = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https", u.host != nil else {
            return (nil, "Enter a full http:// or https:// URL.")
        }
        var hs: [HTTPHeader] = []
        for line in headers.split(whereSeparator: \.isNewline) {
            guard let i = line.firstIndex(of: ":") else { continue }
            let name = line[..<i].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { hs.append(HTTPHeader(name: name, value: value)) }
        }
        return (ReplayRequest(method: m, url: u, headers: hs, body: binaryBody ?? Data(body.utf8)), nil)
    }
}

// MARK: - Sending

/// Talks to Proxima's own listener. The leg to the proxy is trusted via Proxima's CA, so it works even when the CA
/// isn't in the login keychain. Redirects are not followed: a retry shows exactly what the server answered.
private final class ReplayDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let der = try? Data(contentsOf: CertificateAuthority.shared.caCertificateDERURL),
              let ca = SecCertificateCreateWithData(nil, der as CFData) else {
            return completionHandler(.performDefaultHandling, nil)
        }
        SecTrustSetAnchorCertificates(trust, [ca] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, false)
        if SecTrustEvaluateWithError(trust, nil) { completionHandler(.useCredential, URLCredential(trust: trust)) }
        else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension AppModel {
    /// Sends the request again exactly as captured.
    func retry(_ flow: Flow) {
        guard flow.canRetry else { return }
        guard flow.requestBody.count < 10 * 1024 * 1024 else {
            errorMessage = "This request body was too large to store, so it can't be sent again."
            return
        }
        guard let url = URL(string: flow.url) else { errorMessage = "Can't retry: the URL is not valid."; return }
        Task { await send(ReplayRequest(method: flow.method, url: url, headers: flow.requestHeaders, body: flow.requestBody)) }
    }

    func beginEditAndRetry(_ flow: Flow) {
        guard flow.canRetry else { return }
        replayDraft = ReplayDraft(flow: flow)
    }

    func send(_ request: ReplayRequest) async {
        guard status.isRunning else {
            errorMessage = "Start the proxy first. Retries go through Proxima so they are recorded and your rules apply."
            return
        }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [
            "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": port,
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": port,
        ]
        config.httpCookieStorage = nil; config.urlCache = nil; config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: ReplayDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let started = Date()
        do {
            _ = try await session.data(for: request.urlRequest)
        } catch {
            // A 4xx/5xx is not an error here (it is recorded). This is "could not reach Proxima / the connection broke".
            if flows.values.contains(where: { $0.client?.app == "Replay" && $0.startedAt >= started.addingTimeInterval(-1) }) == false {
                errorMessage = "Retry failed: \(error.localizedDescription)"
            }
        }
        if !isRecording { errorMessage = "Recording is paused, so the retry won't appear in the list. Resume recording first."; return }
        revealLatestReplay(since: started, matching: request)
    }

    /// Selects the row the retry created, switching away from a filter that would hide it.
    private func revealLatestReplay(since started: Date, matching r: ReplayRequest) {
        let hit = flows.values
            .filter { $0.client?.app == "Replay" && $0.method == r.method && $0.startedAt >= started.addingTimeInterval(-1) }
            .max { $0.startedAt < $1.startedAt }
        guard let hit else { return }
        switch sidebar {
        case .domain(let h) where h != hit.host: sidebar = .all
        case .app(let k) where k != hit.client: sidebar = .all
        default: break
        }
        selectedFlowID = hit.id
    }
}

// MARK: - Edit & Retry sheet

struct ReplayEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: ReplayDraft
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit & Retry").font(.title3.weight(.semibold))
            HStack(spacing: 8) {
                TextField("Method", text: $draft.method).frame(width: 90)
                TextField("https://…", text: $draft.url)
            }
            .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))

            editor("Headers", hint: "One per line: Name: value", text: $draft.headers, height: 150)
            if draft.binaryBody != nil {
                Text("The body isn't text, so it is sent unchanged.").font(.callout).foregroundStyle(.secondary)
            } else {
                editor("Body", hint: nil, text: $draft.body, height: 200)
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange) }
            HStack {
                Text("Sent through Proxima, so it shows up in Traffic under Replay.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Send") { submit() }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 640)
    }

    private func editor(_ title: String, hint: String?, text: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if let hint { Text(hint).font(.caption).foregroundStyle(.tertiary) }
            }
            TextEditor(text: text)
                .font(.system(size: 12, design: .monospaced))
                .autocorrectionDisabled()
                .frame(height: height)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
        }
    }

    private func submit() {
        let (request, message) = draft.request()
        guard let request else { problem = message; return }
        dismiss()
        Task { await model.send(request) }
    }
}

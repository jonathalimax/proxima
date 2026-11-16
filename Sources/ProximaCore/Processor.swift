import Foundation
import NIOCore
import NIOHTTP1

private let maxStoredBody = 10 * 1024 * 1024
private let hopByHop: Set<String> = ["connection", "proxy-connection", "keep-alive", "proxy-authenticate",
                                      "proxy-authorization", "te", "trailer", "transfer-encoding", "upgrade"]

extension ProxyCore {
    /// Lower-case name of the header Proxima's own Retry adds so the proxy can tell replays apart.
    static let replayHeader = ProxyServer.replayHeader.lowercased()

    /// Handles one request end to end. Returns whether the connection stays open.
    func process(_ req: ProxiedRequest, channel: Channel, tunnel: (host: String, port: Int)?) async -> Bool {
        let head = req.head
        let keepAlive = head.isKeepAlive
        let isHead = head.method == .HEAD

        // 1. Work out the target.
        var scheme = "http", host = "", port = 80, path = "/", query: String?
        var urlString: String?
        if head.uri.contains("://"), let c = URLComponents(string: head.uri), let h = c.host {
            scheme = (c.scheme ?? "http").lowercased(); host = h
            port = c.port ?? (scheme == "https" ? 443 : 80)
            path = c.percentEncodedPath.isEmpty ? "/" : c.percentEncodedPath
            query = c.percentEncodedQuery
            urlString = head.uri
        } else if let tunnel {
            scheme = "https"; host = tunnel.host; port = tunnel.port
            let parts = head.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            path = parts.first.map(String.init) ?? "/"
            if path.isEmpty { path = "/" }
            query = parts.count > 1 ? String(parts[1]) : nil
            let hostPart = port == 443 ? host : "\(host):\(port)"
            urlString = "https://\(hostPart)\(head.uri)"
        } else {
            // Direct hit on the proxy port (e.g. device opens http://<mac-ip>:<port>/cert).
            await serveLocal(path: String(head.uri.split(separator: "?").first ?? "/"), channel: channel, keepAlive: keepAlive)
            return keepAlive
        }
        if host.lowercased() == "proxima.it" || host.lowercased() == "proxima.local" {
            await serveLocal(path: path, channel: channel, keepAlive: keepAlive)
            return keepAlive
        }

        // 2. Create + announce the flow.
        // Requests re-sent from Proxima's own Retry / Edit & Retry carry a marker header: list them under "Replay"
        // instead of guessing an app, and never forward or record the marker itself.
        let isReplay = head.headers.contains(name: Self.replayHeader)
        var flow = Flow(method: head.method.rawValue, scheme: scheme, host: host, port: port, path: path, query: query,
                        requestHeaders: head.headers.filter { $0.name.lowercased() != Self.replayHeader }
                            .map { HTTPHeader(name: $0.name, value: $0.value) },
                        requestBody: req.body.prefix(maxStoredBody).asData)
        let recorded = isIncluded(host)
        let isUpgrade = (head.headers.first(name: "Upgrade") ?? "").lowercased() == "websocket"
        flow.isWebSocket = isUpgrade
        var clientApp: String?
        if recorded {
            let key = isReplay
                ? ClientKey(kind: .mac, device: "This Mac", app: "Replay")
                : await clients.resolve(remote: channel.remoteAddress, userAgent: head.headers.first(name: "User-Agent"))
            flow.client = key; clientApp = key.app
            emit(.flowStarted(flow))
        } else {
            let remote = channel.remoteAddress, emit = self.emit, clients = self.clients
            let ua = head.headers.first(name: "User-Agent"), h = host, pt = port
            Task { emit(.hostSeen(host: h, port: pt, client: await clients.resolve(remote: remote, userAgent: ua))) }
        }
        ProxyLog.write("\(flow.id.uuidString.prefix(6)) → \(head.method.rawValue) \(host)\(path) recorded=\(recorded) tunnel=\(tunnel != nil)")
        let rules = recorded ? ruleStore.rules : RuleSet()
        let t0 = Date()

        // WebSocket: relay the upgraded connection and record every message.
        if isUpgrade {
            await relayWebSocket(req: req, channel: channel, scheme: scheme, host: host, port: port,
                                 path: path, query: query, flow: flow, recorded: recorded)
            return false
        }

        // 3. Map Local, else upstream.
        var status = 502
        var respHeaders: [HTTPHeader] = []
        var respBody = Data()
        var extraDelay: TimeInterval = 0
        var stream: StreamingFetch?

        if let rule = rules.mapLocal.first(where: {
            $0.isEnabled && $0.matcher.matches(scheme: scheme, host: host, port: port, path: path,
                                               method: head.method.rawValue, query: query, app: clientApp)
        }) {
            flow.appliedMapLocalRuleName = rule.name
            extraDelay += rule.delay
            status = rule.statusCode
            switch rule.source {
            case .file(let p):
                let expanded = (p as NSString).expandingTildeInPath
                if let d = try? Data(contentsOf: URL(fileURLWithPath: expanded)) {
                    respBody = d
                    respHeaders.append(HTTPHeader(name: "Content-Type", value: rule.contentType ?? Self.mime(forPath: expanded)))
                } else {
                    status = 500
                    respBody = Data("Proxima Map Local: file not found: \(p)".utf8)
                    respHeaders.append(HTTPHeader(name: "Content-Type", value: "text/plain; charset=utf-8"))
                    flow.errorMessage = "Map Local file not found: \(p)"
                }
            case .inline(let text):
                respBody = Data(text.utf8)
                respHeaders.append(HTTPHeader(name: "Content-Type", value: rule.contentType ?? "application/json; charset=utf-8"))
            }
            respHeaders.append(HTTPHeader(name: "Access-Control-Allow-Origin", value: "*"))
            respHeaders.append(HTTPHeader(name: "X-Proxima-Map-Local", value: rule.name))
            respHeaders.append(contentsOf: rule.extraHeaders)
        } else {
            do {
                guard let urlString, let url = URL(string: urlString) else { throw URLError(.badURL) }
                var ur = URLRequest(url: url)
                ur.httpMethod = head.method.rawValue
                ur.httpShouldHandleCookies = false
                ur.timeoutInterval = 45
                for (name, value) in head.headers {
                    let l = name.lowercased()
                    if hopByHop.contains(l) || l == "host" || l == "content-length" || l == "accept-encoding"
                        || l == Self.replayHeader { continue }
                    ur.addValue(value, forHTTPHeaderField: name)
                }
                // Don't reuse pooled upstream connections: reuse after a lost connection is the path
                // that crashes CFNetwork's connection cache.
                ur.setValue("close", forHTTPHeaderField: "Connection")
                if !req.body.isEmpty { ur.httpBody = req.body }
                let st = StreamingFetch()
                let http = try await st.start(session: session, request: ur)
                status = http.statusCode
                ProxyLog.write("\(flow.id.uuidString.prefix(6)) upstream \(status) after \(Int(Date().timeIntervalSince(t0) * 1000))ms")
                respHeaders = Self.headers(from: http)
                stream = st
                channel.closeFuture.whenComplete { _ in st.cancel() }
                // Show status immediately; body keeps streaming below.
                flow.statusCode = status
                flow.responseHeaders = respHeaders
                if recorded { emit(.flowUpdated(flow)) }
            } catch {
                status = 502
                ProxyLog.write("\(flow.id.uuidString.prefix(6)) upstream FAILED: \(error.localizedDescription)")
                respBody = Data("Proxima: upstream request failed: \(error.localizedDescription)".utf8)
                respHeaders = [HTTPHeader(name: "Content-Type", value: "text/plain; charset=utf-8")]
                flow.errorMessage = error.localizedDescription
                flow.state = .failed
            }
        }

        // 4. Delay rules + throttle.
        var delay = rules.throttle.latency + extraDelay
        if let dr = rules.delays.first(where: {
            $0.isEnabled && $0.matcher.matches(scheme: scheme, host: host, port: port, path: path,
                                               method: head.method.rawValue, query: query, app: clientApp)
        }) {
            let j = dr.jitter > 0 ? Double.random(in: -dr.jitter...dr.jitter) : 0
            delay += max(0, dr.delay + j)
        }
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }

        // 5. Reply.
        var pacing: TimeInterval = 0
        let noBodyStatus = isHead || status == 204 || status == 304 || (100..<200).contains(status)
        if let st = stream, !noBodyStatus {
            let r = await Self.streamResponse(channel: channel, status: status, headers: respHeaders, chunks: st.chunks,
                                              keepAlive: keepAlive, kbps: rules.throttle.downloadKbps)
            respBody = r.stored; pacing = r.pacing
            if let err = r.error {
                flow.errorMessage = err; flow.state = .failed
                channel.close(promise: nil)
            }
        } else {
            stream?.cancel()
            pacing = await Self.writeResponse(channel: channel, status: status, headers: respHeaders, body: respBody,
                                              keepAlive: keepAlive, isHead: isHead, kbps: rules.throttle.downloadKbps)
        }
        flow.statusCode = status
        flow.responseHeaders = respHeaders
        flow.responseBody = respBody.prefix(maxStoredBody).asData
        flow.appliedDelay = delay + pacing
        flow.duration = Date().timeIntervalSince(t0)
        if flow.state != .failed { flow.state = .completed }
        if recorded { emit(.flowUpdated(flow)) }
        ProxyLog.write("\(flow.id.uuidString.prefix(6)) done \(status) \(respBody.count)B \(Int((flow.duration ?? 0) * 1000))ms")
        if !keepAlive { channel.close(promise: nil) }
        return keepAlive
    }

    // MARK: Response writing

    /// Returns the seconds spent pacing the body for bandwidth throttling.
    static func writeResponse(channel: Channel, status: Int, headers: [HTTPHeader], body: Data,
                              keepAlive: Bool, isHead: Bool, kbps: Int?) async -> TimeInterval {
        var h = HTTPHeaders()
        for x in headers {
            let l = x.name.lowercased()
            if hopByHop.contains(l) || l == "content-encoding" || l == "content-length" { continue }
            h.add(name: x.name, value: x.value)
        }
        let noBody = isHead || status == 204 || status == 304 || (100..<200).contains(status)
        if status != 204 && status != 304 { h.add(name: "Content-Length", value: String(body.count)) }
        if !keepAlive { h.add(name: "Connection", value: "close") }
        let rh = HTTPResponseHead(version: .http1_1, status: HTTPResponseStatus(statusCode: status), headers: h)
        channel.write(HTTPServerResponsePart.head(rh), promise: nil)

        var pacing: TimeInterval = 0
        if !noBody && !body.isEmpty {
            if let kbps, kbps > 0 {
                let bytesPerSecond = Double(kbps) * 1000 / 8
                let interval = 0.05
                let chunk = max(256, Int(bytesPerSecond * interval))
                var offset = 0
                let start = Date()
                channel.flush()
                while offset < body.count {
                    let end = min(offset + chunk, body.count)
                    try? await channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: body[body.startIndex + offset ..< body.startIndex + end])))).get()
                    offset = end
                    if offset < body.count { try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000)) }
                }
                pacing = Date().timeIntervalSince(start)
            } else {
                channel.write(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: body))), promise: nil)
            }
        }
        _ = try? await channel.writeAndFlush(HTTPServerResponsePart.end(nil)).get()
        return pacing
    }

    /// Forwards body chunks as they arrive using chunked encoding. Returns the stored (capped) body.
    static func streamResponse(channel: Channel, status: Int, headers: [HTTPHeader], chunks: AsyncThrowingStream<Data, Error>,
                               keepAlive: Bool, kbps: Int?) async -> (stored: Data, pacing: TimeInterval, error: String?) {
        var h = HTTPHeaders()
        for x in headers {
            let l = x.name.lowercased()
            if hopByHop.contains(l) || l == "content-encoding" || l == "content-length" { continue }
            h.add(name: x.name, value: x.value)
        }
        h.add(name: "Transfer-Encoding", value: "chunked")
        if !keepAlive { h.add(name: "Connection", value: "close") }
        let rh = HTTPResponseHead(version: .http1_1, status: HTTPResponseStatus(statusCode: status), headers: h)
        channel.writeAndFlush(HTTPServerResponsePart.head(rh), promise: nil)

        var stored = Data()
        var pacing: TimeInterval = 0
        var failure: String?
        do {
            for try await chunk in chunks {
                if stored.count < maxStoredBody { stored.append(chunk.prefix(maxStoredBody - stored.count)) }
                guard channel.isActive else { break }
                if let kbps, kbps > 0 {
                    let bps = Double(kbps) * 1000 / 8
                    let slice = max(256, Int(bps * 0.05))
                    var offset = 0
                    while offset < chunk.count {
                        let end = min(offset + slice, chunk.count)
                        try? await channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: chunk[chunk.startIndex + offset ..< chunk.startIndex + end])))).get()
                        offset = end
                        try? await Task.sleep(nanoseconds: 50_000_000)
                        pacing += 0.05
                    }
                } else {
                    channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: chunk))), promise: nil)
                }
            }
        } catch { failure = error.localizedDescription }
        if failure == nil { _ = try? await channel.writeAndFlush(HTTPServerResponsePart.end(nil)).get() }
        return (stored, pacing, failure)
    }

    // MARK: Local endpoints (/cert)

    func serveLocal(path: String, channel: Channel, keepAlive: Bool) async {
        var status = 200
        var ct = "text/html; charset=utf-8"
        var body = Data()
        var extra: [HTTPHeader] = []
        switch path {
        case "/cert", "/cert.cer", "/ca.cer":
            if let d = ca.caDER() {
                body = d; ct = "application/x-x509-ca-cert"
                extra.append(HTTPHeader(name: "Content-Disposition", value: "attachment; filename=\"ProximaCA.cer\""))
            } else { status = 500; body = Data("CA not available".utf8) }
        case "/cert.pem", "/ca.pem":
            if let d = ca.caPEM() { body = d; ct = "application/x-pem-file" } else { status = 500 }
        default:
            body = Data("""
            <!doctype html><meta name=viewport content="width=device-width,initial-scale=1">
            <body style="font-family:-apple-system,sans-serif;max-width:480px;margin:40px auto;padding:0 20px">
            <h2>Proxima</h2><p>The proxy is running on port \(port).</p>
            <p><a href="/cert"><b>Download the Proxima CA certificate</b></a></p>
            <p>iOS: Settings → Profile Downloaded → Install, then Settings → General → About → Certificate Trust Settings → enable Proxima Root CA.</p>
            </body>
            """.utf8)
        }
        _ = await Self.writeResponse(channel: channel, status: status,
                                     headers: [HTTPHeader(name: "Content-Type", value: ct)] + extra,
                                     body: body, keepAlive: keepAlive, isHead: false, kbps: nil)
        if !keepAlive { channel.close(promise: nil) }
    }

    // MARK: Helpers

    static func headers(from resp: HTTPURLResponse) -> [HTTPHeader] {
        var out: [HTTPHeader] = []
        for (k, v) in resp.allHeaderFields {
            guard let name = k as? String, let value = v as? String else { continue }
            if name.lowercased() == "set-cookie" {
                // Foundation joins repeated Set-Cookie with ", " — split them back apart (ignoring Expires dates).
                let marked = value.replacingOccurrences(of: ",\\s*(?=[^;,=\\s]+=)", with: "\u{1}", options: .regularExpression)
                for part in marked.split(separator: "\u{1}") { out.append(HTTPHeader(name: name, value: String(part))) }
            } else {
                out.append(HTTPHeader(name: name, value: value))
            }
        }
        return out.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    static func mime(forPath p: String) -> String {
        switch (p as NSString).pathExtension.lowercased() {
        case "json": return "application/json; charset=utf-8"
        case "html", "htm": return "text/html; charset=utf-8"
        case "txt": return "text/plain; charset=utf-8"
        case "xml": return "application/xml; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js": return "application/javascript; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "webp": return "image/webp"
        case "pdf": return "application/pdf"
        case "mp4": return "video/mp4"
        case "csv": return "text/csv; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

private extension Sequence where Element == UInt8 {
    var asData: Data { Data(self) }
}

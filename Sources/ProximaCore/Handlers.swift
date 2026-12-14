import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOSSL

struct ProxiedRequest {
    var head: HTTPRequestHead
    var body: Data
}

func parseAuthority(_ s: String, defaultPort: Int) -> (String, Int) {
    if s.hasPrefix("["), let end = s.firstIndex(of: "]") {
        let host = String(s[s.index(after: s.startIndex)..<end])
        let rest = s[s.index(after: end)...]
        if rest.hasPrefix(":"), let p = Int(rest.dropFirst()) { return (host, p) }
        return (host, defaultPort)
    }
    if let idx = s.lastIndex(of: ":"), s.filter({ $0 == ":" }).count == 1, let p = Int(s[s.index(after: idx)...]) {
        return (String(s[..<idx]), p)
    }
    return (s, defaultPort)
}

/// Reads HTTP requests (plain proxy requests, or decrypted ones inside a MITM tunnel) and processes them serially.
final class ProxyFrontHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    let core: ProxyCore
    let tunnel: (host: String, port: Int)?     // non-nil inside a decrypted CONNECT tunnel
    private var head: HTTPRequestHead?
    private var body = ByteBuffer()
    private var queue: [ProxiedRequest] = []
    private var busy = false
    private var sawRequest = false
    private var reportedFailure = false

    init(core: ProxyCore, tunnel: (host: String, port: Int)?) { self.core = core; self.tunnel = tunnel }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            head = h; body.clear()
            if h.headers.first(name: "Expect")?.lowercased().contains("100-continue") == true {
                context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .continue))), promise: nil)
                context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
            }
        case .body(var b):
            body.writeBuffer(&b)
        case .end:
            guard let h = head else { return }
            head = nil
            let req = ProxiedRequest(head: h, body: Data(body.readableBytesView))
            body.clear()
            if tunnel == nil, h.method == .CONNECT { handleConnect(context: context, head: h); return }
            sawRequest = true
            queue.append(req)
            pump(context: context)
        }
    }

    private func pump(context: ChannelHandlerContext) {
        guard !busy, !queue.isEmpty else { return }
        busy = true
        let req = queue.removeFirst()
        let channel = context.channel, loop = context.eventLoop
        let core = self.core, tunnel = self.tunnel
        Task {
            let keepAlive = await core.process(req, channel: channel, tunnel: tunnel)
            loop.execute {
                self.busy = false
                if keepAlive, channel.isActive { self.pump(context: context) }
            }
        }
    }

    // MARK: CONNECT

    private func handleConnect(context: ChannelHandlerContext, head: HTTPRequestHead) {
        let (host, port) = parseAuthority(head.uri, defaultPort: 443)
        let core = self.core
        if core.shouldBypass(host) {
            core.connectUpstream(on: context.eventLoop, host: host, port: port).whenComplete { result in
                switch result {
                case .failure:
                    self.reject(context: context, status: .badGateway)
                case .success(let upstream):
                    core.reportTunnel(host: host, port: port, client: context.channel)
                    self.switchToRaw(context: context) { ch in core.glue(client: ch, upstream: upstream, initial: nil) }
                }
            }
        } else {
            switchToRaw(context: context) { ch in
                ch.pipeline.addHandler(TLSSniffHandler(core: core, host: host, port: port))
            }
        }
    }

    private func reject(context: ChannelHandlerContext, status: HTTPResponseStatus) {
        var h = HTTPHeaders(); h.add(name: "Content-Length", value: "0"); h.add(name: "Connection", value: "close")
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: status, headers: h))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in context.close(promise: nil) }
    }

    /// Strips the HTTP codecs, installs `install`, then replies "200 Connection Established" as raw bytes.
    private func switchToRaw(context: ChannelHandlerContext, install: @escaping (Channel) -> EventLoopFuture<Void>) {
        let channel = context.channel
        channel.pipeline.removeHandler(name: "http.enc")
            .flatMap { channel.pipeline.removeHandler(name: "http.dec") }
            .flatMap { install(channel) }
            .flatMap { channel.pipeline.removeHandler(context: context) }
            .flatMap { channel.writeAndFlush(ByteBuffer(string: "HTTP/1.1 200 Connection Established\r\n\r\n")) }
            .whenFailure { _ in channel.close(promise: nil) }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if let tunnel, !sawRequest, !reportedFailure, error is NIOSSLError {
            reportedFailure = true
            let from = context.remoteAddress?.ipAddress ?? "?"
            ProxyLog.write("TLS handshake FAILED \(tunnel.host):\(tunnel.port) from \(from): \(error)")
            var f = Flow(method: "CONNECT", scheme: "https", host: tunnel.host, port: tunnel.port, path: "/")
            f.state = .failed
            f.errorMessage = "TLS handshake failed. The client does not trust the Proxima CA, or the app pins its certificate. Install/trust the CA, or add \(tunnel.host) to SSL Bypass."
            f.duration = 0
            core.emit(.flowStarted(f)); core.emit(.flowUpdated(f))
        }
        context.close(promise: nil)
    }
}

/// First bytes after CONNECT: TLS ClientHello → MITM; anything else → opaque tunnel.
final class TLSSniffHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    let core: ProxyCore, host: String, port: Int
    private var decided = false

    init(core: ProxyCore, host: String, port: Int) { self.core = core; self.host = host; self.port = port }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !decided else { context.fireChannelRead(data); return }
        decided = true
        let buf = unwrapInboundIn(data)
        let first = buf.getInteger(at: buf.readerIndex, as: UInt8.self)
        if first == 0x16 {
            do {
                let ctx = try core.ca.sslContext(for: host)
                try context.pipeline.syncOperations.addHandlers([
                    NIOSSLServerHandler(context: ctx),
                    HTTPResponseEncoder(),
                    ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes)),
                    ProxyFrontHandler(core: core, tunnel: (host, port)),
                ], position: .after(self))
                context.fireChannelRead(data)
                _ = context.pipeline.removeHandler(context: context)
            } catch {
                context.close(promise: nil)
            }
        } else {
            let channel = context.channel
            let core = self.core, host = self.host, port = self.port
            channel.setOption(ChannelOptions.autoRead, value: false).whenComplete { _ in }
            core.connectUpstream(on: context.eventLoop, host: host, port: port).whenComplete { result in
                switch result {
                case .failure: channel.close(promise: nil)
                case .success(let upstream):
                    core.reportTunnel(host: host, port: port, client: channel)
                    core.glue(client: channel, upstream: upstream, initial: buf).whenComplete { _ in
                        _ = channel.pipeline.removeHandler(context: context)
                        channel.setOption(ChannelOptions.autoRead, value: true).whenComplete { _ in channel.read() }
                    }
                }
            }
        }
    }
}

extension ProxyCore {
    func connectUpstream(on loop: EventLoop, host: String, port: Int) -> EventLoopFuture<Channel> {
        ClientBootstrap(group: loop).connectTimeout(.seconds(15)).connect(host: host, port: port)
    }

    func glue(client: Channel, upstream: Channel, initial: ByteBuffer?) -> EventLoopFuture<Void> {
        let (a, b) = GlueHandler.matchedPair()
        return upstream.pipeline.addHandler(b)
            .flatMap { client.pipeline.addHandler(a) }
            .flatMap { initial.map { upstream.writeAndFlush($0) } ?? upstream.eventLoop.makeSucceededVoidFuture() }
    }

    func reportTunnel(host: String, port: Int, client: Channel) {
        guard isIncluded(host) else {   // untouched traffic: only noted for the "Discovered" list
            let remote = client.remoteAddress, emit = self.emit, clients = self.clients
            Task { emit(.hostSeen(host: host, port: port, client: await clients.resolve(remote: remote, userAgent: nil))) }
            return
        }
        var f = Flow(method: "CONNECT", scheme: "https", host: host, port: port, path: "/")
        f.isTunnelOnly = true; f.statusCode = 200; f.state = .completed
        emit(.flowStarted(f))
        let start = f.startedAt
        client.closeFuture.whenComplete { [emit] _ in
            var done = f; done.duration = Date().timeIntervalSince(start)
            emit(.flowUpdated(done))
        }
    }
}

/// Bidirectional byte pipe between two channels.
final class GlueHandler: ChannelDuplexHandler {
    typealias InboundIn = NIOAny
    typealias OutboundIn = NIOAny
    typealias OutboundOut = NIOAny

    private var partner: GlueHandler?
    private var context: ChannelHandlerContext?

    static func matchedPair() -> (GlueHandler, GlueHandler) {
        let a = GlueHandler(), b = GlueHandler()
        a.partner = b; b.partner = a
        return (a, b)
    }

    func handlerAdded(context: ChannelHandlerContext) { self.context = context }
    func handlerRemoved(context: ChannelHandlerContext) { self.context = nil; partner = nil }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) { partner?.context?.write(data, promise: nil) }
    func channelReadComplete(context: ChannelHandlerContext) { partner?.context?.flush() }
    func channelInactive(context: ChannelHandlerContext) { partner?.context?.close(promise: nil) }
    func errorCaught(context: ChannelHandlerContext, error: Error) { partner?.context?.close(promise: nil); context.close(promise: nil) }
}

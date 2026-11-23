import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOSSL

private let maxStoredMessage = 1024 * 1024

// MARK: - Frame parser (RFC 6455)

/// Incrementally parses WebSocket frames from one direction and reports complete messages.
final class WSFrameParser {
    private var buf: [UInt8] = []
    private var fragKind: WSMessage.Kind?
    private var frag = Data()
    private var fragSize = 0
    private var broken = false
    private let onMessage: (WSMessage.Kind, Data, Int) -> Void

    init(onMessage: @escaping (WSMessage.Kind, Data, Int) -> Void) { self.onMessage = onMessage }

    func feed(_ bytes: [UInt8]) {
        guard !broken else { return }
        buf.append(contentsOf: bytes)
        while buf.count >= 2 {
            let b0 = buf[0], b1 = buf[1]
            let fin = b0 & 0x80 != 0
            let opcode = b0 & 0x0F
            let masked = b1 & 0x80 != 0
            var len = Int(b1 & 0x7F)
            var idx = 2
            if len == 126 {
                guard buf.count >= 4 else { return }
                len = Int(buf[2]) << 8 | Int(buf[3]); idx = 4
            } else if len == 127 {
                guard buf.count >= 10 else { return }
                len = 0; for i in 2..<10 { len = (len << 8) | Int(buf[i]) }; idx = 10
                if len < 0 || len > 64 * 1024 * 1024 { broken = true; buf = []; return }
            }
            var mask: [UInt8] = []
            if masked {
                guard buf.count >= idx + 4 else { return }
                mask = Array(buf[idx..<idx + 4]); idx += 4
            }
            guard buf.count >= idx + len else {
                if len > 64 * 1024 * 1024 { broken = true; buf = [] }
                return
            }
            var payload = Array(buf[idx..<idx + len])
            buf.removeFirst(idx + len)
            if masked { for i in 0..<payload.count { payload[i] ^= mask[i & 3] } }
            handle(fin: fin, opcode: opcode, payload: payload)
        }
    }

    private func handle(fin: Bool, opcode: UInt8, payload: [UInt8]) {
        switch opcode {
        case 0x8: onMessage(.close, Data(payload.prefix(maxStoredMessage)), payload.count)
        case 0x9: onMessage(.ping, Data(payload.prefix(maxStoredMessage)), payload.count)
        case 0xA: onMessage(.pong, Data(payload.prefix(maxStoredMessage)), payload.count)
        case 0x1, 0x2, 0x0:
            if opcode != 0 { fragKind = opcode == 0x1 ? .text : .binary; frag = Data(); fragSize = 0 }
            if frag.count < maxStoredMessage { frag.append(contentsOf: payload.prefix(maxStoredMessage - frag.count)) }
            fragSize += payload.count
            if fin, let kind = fragKind {
                onMessage(kind, frag, fragSize)
                fragKind = nil; frag = Data(); fragSize = 0
            }
        default: break
        }
    }
}

// MARK: - Session (one per socket)

final class WSSession: @unchecked Sendable {
    private let lock = NSLock()
    private var flow: Flow
    private var finished = false
    private let emit: @Sendable (ProxyEvent) -> Void
    private let record: Bool

    init(flow: Flow, record: Bool, emit: @escaping @Sendable (ProxyEvent) -> Void) {
        self.flow = flow; self.record = record; self.emit = emit
    }

    func opened(status: Int, headers: [HTTPHeader]) {
        guard record else { return }
        lock.lock(); flow.statusCode = status; flow.responseHeaders = headers; let f = flow; lock.unlock()
        emit(.flowUpdated(f))
    }

    func message(_ dir: WSMessage.Direction, _ kind: WSMessage.Kind, _ data: Data, _ size: Int) {
        guard record else { return }
        emit(.wsMessage(flowID: flow.id, message: WSMessage(direction: dir, kind: kind, data: data, size: size)))
    }

    func finish(error: String? = nil) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        flow.duration = Date().timeIntervalSince(flow.startedAt)
        if let error { flow.errorMessage = error; flow.state = .failed } else { flow.state = .completed }
        let f = flow
        lock.unlock()
        if record { emit(.flowUpdated(f)) }
    }
}

// MARK: - Byte pipe

struct WSHandshake { var head: [UInt8]; var leftover: ByteBuffer }

/// Sits on one side of the connection and forwards raw bytes to the other side, parsing frames on the way.
/// The upstream side first captures the HTTP 101 response (`handshake` promise), then switches to piping.
final class WSPipe: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    private let session: WSSession
    private var partner: Channel?
    private var parser: WSFrameParser?
    private var handshake: EventLoopPromise<WSHandshake>?
    private var hsBuf = ByteBuffer()
    private var pending = ByteBuffer()
    private var piping: Bool

    init(session: WSSession, partner: Channel?, parser: WSFrameParser?, handshake: EventLoopPromise<WSHandshake>? = nil) {
        self.session = session; self.partner = partner; self.parser = parser
        self.handshake = handshake; piping = handshake == nil
    }

    /// Upstream side, on its event loop: handshake finished → start forwarding to the client.
    func start(partner: Channel, parser: WSFrameParser?, leftover: ByteBuffer) {
        self.partner = partner; self.parser = parser; piping = true
        var all = leftover
        all.writeBuffer(&pending); pending.clear()
        if all.readableBytes > 0 { forward(all) }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var b = unwrapInboundIn(data)
        if let promise = handshake {
            hsBuf.writeBuffer(&b)
            let view = Array(hsBuf.readableBytesView)
            if let end = Self.headerEnd(view) {
                handshake = nil
                var left = hsBuf
                left.moveReaderIndex(forwardBy: end)
                promise.succeed(WSHandshake(head: Array(view.prefix(end)), leftover: ByteBuffer(bytes: Array(left.readableBytesView))))
                hsBuf.clear()
            } else if view.count > 64 * 1024 {
                handshake = nil; promise.fail(ChannelError.inputClosed)
            }
            return
        }
        if !piping { pending.writeBuffer(&b); return }
        forward(b)
    }

    private func forward(_ b: ByteBuffer) {
        if let parser { parser.feed(Array(b.readableBytesView)) }
        partner?.writeAndFlush(b, promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if let promise = handshake { handshake = nil; promise.fail(ChannelError.ioOnClosedChannel) }
        session.finish()
        partner?.close(promise: nil)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if let promise = handshake { handshake = nil; promise.fail(error) }
        session.finish()
        partner?.close(promise: nil)
        context.close(promise: nil)
    }

    private static func headerEnd(_ v: [UInt8]) -> Int? {
        guard v.count >= 4 else { return nil }
        for i in 0...(v.count - 4) where v[i] == 13 && v[i + 1] == 10 && v[i + 2] == 13 && v[i + 3] == 10 { return i + 4 }
        return nil
    }
}

// MARK: - Relay entry point

extension ProxyCore {
    /// Takes over the client connection: connects upstream, forwards the upgrade, then relays raw frames both ways.
    func relayWebSocket(req: ProxiedRequest, channel: Channel, scheme: String, host: String, port: Int,
                        path: String, query: String?, flow: Flow, recorded: Bool) async {
        let head = req.head
        let session = WSSession(flow: flow, record: recorded, emit: emit)
        let tls = scheme == "https" || scheme == "wss"
        let hsPromise = group.next().makePromise(of: WSHandshake.self)
        let upPipe = WSPipe(session: session, partner: nil, parser: nil, handshake: hsPromise)
        let sni: String? = host.rangeOfCharacter(from: .letters) == nil ? nil : host

        func failClient(_ message: String) async {
            ProxyLog.write("\(flow.id.uuidString.prefix(6)) websocket FAILED: \(message)")
            session.finish(error: message)
            _ = await Self.writeResponse(channel: channel, status: 502,
                                         headers: [HTTPHeader(name: "Content-Type", value: "text/plain; charset=utf-8")],
                                         body: Data("Proxima: WebSocket upstream failed: \(message)".utf8),
                                         keepAlive: false, isHead: false, kbps: nil)
            channel.close(promise: nil)
        }

        // 1. Connect upstream.
        let upstream: Channel
        do {
            upstream = try await ClientBootstrap(group: group)
                .connectTimeout(.seconds(15))
                .channelInitializer { ch in
                    do {
                        if tls {
                            let ctx = try NIOSSLContext(configuration: .makeClientConfiguration())
                            try ch.pipeline.syncOperations.addHandler(NIOSSLClientHandler(context: ctx, serverHostname: sni))
                        }
                        try ch.pipeline.syncOperations.addHandler(upPipe)
                        return ch.eventLoop.makeSucceededVoidFuture()
                    } catch { return ch.eventLoop.makeFailedFuture(error) }
                }
                .connect(host: host, port: port).get()
        } catch { return await failClient(error.localizedDescription) }

        // 2. Forward the upgrade request (without extensions, so frames stay uncompressed and readable).
        var raw = "\(head.method.rawValue) \(path)\(query.map { "?" + $0 } ?? "") HTTP/1.1\r\n"
        let skipped: Set<String> = ["proxy-connection", "proxy-authorization", "sec-websocket-extensions"]
        for (name, value) in head.headers where !skipped.contains(name.lowercased()) { raw += "\(name): \(value)\r\n" }
        raw += "\r\n"
        upstream.writeAndFlush(ByteBuffer(string: raw), promise: nil)

        // 3. Wait for the server's answer.
        let timeout = upstream.eventLoop.scheduleTask(in: .seconds(15)) { hsPromise.fail(ChannelError.connectTimeout(.seconds(15))) }
        let hs: WSHandshake
        do { hs = try await hsPromise.futureResult.get(); timeout.cancel() }
        catch { upstream.close(promise: nil); return await failClient(error.localizedDescription) }

        let headText = String(decoding: hs.head, as: UTF8.self)
        let lines = headText.components(separatedBy: "\r\n")
        let status = lines.first.flatMap { $0.split(separator: " ").dropFirst().first.flatMap { Int($0) } } ?? 0
        let respHeaders: [HTTPHeader] = lines.dropFirst().compactMap { l in
            guard let i = l.firstIndex(of: ":") else { return nil }
            return HTTPHeader(name: String(l[..<i]), value: l[l.index(after: i)...].trimmingCharacters(in: .whitespaces))
        }
        ProxyLog.write("\(flow.id.uuidString.prefix(6)) websocket \(host)\(path) → \(status)")
        session.opened(status: status, headers: respHeaders)
        let parsing = recorded && status == 101

        // 4. Switch the client connection from HTTP to raw bytes, and 5. send the 101 (or error) answer.
        // All of it runs in ONE event-loop tick: swapping handlers from a Swift-concurrency thread, one await at a
        // time, let client bytes arrive between steps and hit a half-removed pipeline (use-after-free, SIGSEGV).
        // The relay handler is added first so any bytes the HTTP decoder hands back on removal reach it.
        let clientParser = parsing ? WSFrameParser { kind, data, size in session.message(.sent, kind, data, size) } : nil
        let relay = WSPipe(session: session, partner: upstream, parser: clientParser)
        let head101 = ByteBuffer(bytes: hs.head)
        do {
            try await channel.eventLoop.flatSubmit { () -> EventLoopFuture<Void> in
                let p = channel.pipeline
                return p.addHandler(relay)
                    .flatMap { p.handler(type: ProxyFrontHandler.self) }.flatMap { p.removeHandler($0) }
                    .flatMap { p.handler(type: ByteToMessageHandler<HTTPRequestDecoder>.self) }.flatMap { p.removeHandler($0) }
                    .flatMap { p.handler(type: HTTPResponseEncoder.self) }.flatMap { p.removeHandler($0) }
                    .map { channel.writeAndFlush(head101, promise: nil) }
            }.get()
        } catch {
            upstream.close(promise: nil)
            session.finish(error: error.localizedDescription)
            channel.close(promise: nil)
            return
        }

        // 6. Start relaying server → client.
        let serverParser = parsing ? WSFrameParser { kind, data, size in session.message(.received, kind, data, size) } : nil
        upstream.eventLoop.execute { upPipe.start(partner: channel, parser: serverParser, leftover: hs.leftover) }
    }
}

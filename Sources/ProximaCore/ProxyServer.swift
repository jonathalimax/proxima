import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1

/// Shared state for every connection.
final class ProxyCore: @unchecked Sendable {
    let ruleStore: RuleStore
    let ca = CertificateAuthority.shared
    let group: EventLoopGroup
    private let sessionConfig: URLSessionConfiguration
    let clients = ClientResolver()
    let emit: @Sendable (ProxyEvent) -> Void
    var port: Int = 9090

    /// A fresh session for every upstream request. One shared URLSession means one shared CFNetwork connection
    /// cache, and CFNetwork asserts (SIGABRT in `Tube::initialize`) when a pooled connection dies while other
    /// requests to the same host are queued behind it. Isolated sessions can never queue behind each other.
    /// The caller must `finishTasksAndInvalidate()` it once its task is created.
    func makeSession() -> URLSession {
        URLSession(configuration: sessionConfig, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    init(ruleStore: RuleStore, group: EventLoopGroup, emit: @escaping @Sendable (ProxyEvent) -> Void) {
        self.ruleStore = ruleStore; self.group = group; self.emit = emit
        let cfg = URLSessionConfiguration.ephemeral
        // Always go DIRECT. A PAC script is the one override macOS honours even when the system proxy
        // points at this very app (otherwise our upstream requests loop back into ourselves).
        cfg.connectionProxyDictionary = [
            kCFNetworkProxiesProxyAutoConfigEnable as String: 1,
            kCFNetworkProxiesProxyAutoConfigJavaScript as String: "function FindProxyForURL(url, host) { return 'DIRECT'; }",
        ]
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.timeoutIntervalForRequest = 300
        cfg.httpMaximumConnectionsPerHost = 64
        sessionConfig = cfg
    }

    /// Host is on the user's include list (the only hosts Proxima decrypts/records).
    func isIncluded(_ host: String) -> Bool {
        ruleStore.rules.includeHosts.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty && Glob.hostMatches($0, host) }
    }

    /// Raw tunnel (no decryption): not included, or explicitly SSL-bypassed.
    func shouldBypass(_ host: String) -> Bool {
        !isIncluded(host) || ruleStore.rules.sslBypassHosts.contains { Glob.hostMatches($0, host) }
    }
}

final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)   // hand the 3xx straight back to the client
    }
}

public final class ProxyServer: @unchecked Sendable {
    /// Header the app adds to Retry / Edit & Retry requests. The proxy lists them under "Replay" and strips it.
    public static let replayHeader = "X-Proxima-Replay"

    public let events: AsyncStream<ProxyEvent>
    private let continuation: AsyncStream<ProxyEvent>.Continuation
    private let ruleStore: RuleStore
    private let core: ProxyCore
    private let lock = NSLock()
    private var serverChannel: Channel?
    private var _status = ProxyStatus()

    public init(ruleStore: RuleStore) {
        let (stream, cont) = AsyncStream.makeStream(of: ProxyEvent.self, bufferingPolicy: .unbounded)
        events = stream; continuation = cont
        self.ruleStore = ruleStore
        core = ProxyCore(ruleStore: ruleStore, group: MultiThreadedEventLoopGroup.singleton) { cont.yield($0) }
    }

    public var status: ProxyStatus { readStatus() }
    private func readStatus() -> ProxyStatus { lock.lock(); defer { lock.unlock() }; return _status }

    private func setChannel(_ c: Channel?) { lock.lock(); serverChannel = c; lock.unlock() }
    private func takeChannel() -> Channel? { lock.lock(); defer { lock.unlock() }; let c = serverChannel; serverChannel = nil; return c }
    private func setStatus(_ s: ProxyStatus) { lock.lock(); _status = s; lock.unlock() }

    public func start(port: Int) async throws {
        await stop()
        do { try core.ca.ensureCA() } catch {
            setStatus(ProxyStatus(isRunning: false, port: port, lanAddresses: [], lastError: error.localizedDescription))
            throw error
        }
        core.port = port
        let core = self.core
        let bootstrap = ServerBootstrap(group: core.group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { ch in
                ch.pipeline.addHandler(HTTPResponseEncoder(), name: "http.enc").flatMap {
                    ch.pipeline.addHandler(ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes)), name: "http.dec")
                }.flatMap {
                    ch.pipeline.addHandler(ProxyFrontHandler(core: core, tunnel: nil))
                }
            }
        do {
            let ch = try await bootstrap.bind(host: "0.0.0.0", port: port).get()
            setChannel(ch)
            setStatus(ProxyStatus(isRunning: true, port: port, lanAddresses: NetworkInfo.lanIPv4Addresses(), lastError: nil))
        } catch {
            setStatus(ProxyStatus(isRunning: false, port: port, lanAddresses: [], lastError: "Could not listen on port \(port): \(error.localizedDescription)"))
            throw error
        }
    }

    public func stop() async {
        let ch = takeChannel()
        if let ch { try? await ch.close().get() }
        let s = status
        setStatus(ProxyStatus(isRunning: false, port: s.port, lanAddresses: [], lastError: s.lastError))
    }
}

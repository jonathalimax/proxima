import Foundation

// MARK: - Flow (one captured HTTP exchange)

public struct HTTPHeader: Hashable, Sendable, Codable {
    public var name: String
    public var value: String
    public init(name: String, value: String) { self.name = name; self.value = value }
}

public enum FlowState: String, Sendable, Codable { case pending, completed, failed }

/// One WebSocket message (a complete message, not a frame).
public struct WSMessage: Identifiable, Hashable, Sendable {
    public enum Direction: String, Sendable { case sent, received }      // sent = client → server
    public enum Kind: String, Sendable { case text, binary, ping, pong, close }
    public let id = UUID()
    public var direction: Direction
    public var kind: Kind
    public var data: Data          // capped at 1 MB
    public var size: Int           // real payload size
    public var time: Date
    public init(direction: Direction, kind: Kind, data: Data, size: Int, time: Date = Date()) {
        self.direction = direction; self.kind = kind; self.data = data; self.size = size; self.time = time
    }
    public var text: String? { String(data: data, encoding: .utf8) }
    /// Close frames: status code + reason.
    public var closeInfo: (code: Int, reason: String)? {
        guard kind == .close, data.count >= 2 else { return nil }
        let b = [UInt8](data)
        return (Int(b[0]) << 8 | Int(b[1]), String(decoding: b.dropFirst(2), as: UTF8.self))
    }
}

public enum ClientKind: String, Sendable, Hashable { case mac, simulator, device }

/// Which app / device a request came from.
public struct ClientKey: Hashable, Sendable {
    public var kind: ClientKind
    public var device: String     // "This Mac", simulator name, or device IP
    public var app: String
    public init(kind: ClientKind, device: String, app: String) { self.kind = kind; self.device = device; self.app = app }
}

public struct Flow: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var method: String
    public var scheme: String            // "http" | "https"
    public var host: String
    public var port: Int
    public var path: String              // path only, no query
    public var query: String?            // without leading "?"
    public var requestHeaders: [HTTPHeader]
    public var requestBody: Data
    public var statusCode: Int?
    public var responseHeaders: [HTTPHeader]
    public var responseBody: Data
    public var state: FlowState
    public var errorMessage: String?
    public var startedAt: Date
    public var duration: TimeInterval?   // seconds, total (includes injected delay)
    public var appliedMapLocalRuleName: String?   // set when served from Map Local
    public var appliedDelay: TimeInterval         // seconds injected by delay rules / throttle
    public var isTunnelOnly: Bool        // HTTPS CONNECT not decrypted (passthrough)
    public var client: ClientKey?        // app + device the request came from (nil = unknown)
    public var isWebSocket: Bool         // upgraded to a WebSocket; messages arrive as .wsMessage events

    public init(id: UUID = UUID(), method: String, scheme: String, host: String, port: Int,
                path: String, query: String? = nil, requestHeaders: [HTTPHeader] = [],
                requestBody: Data = Data(), startedAt: Date = Date()) {
        self.id = id; self.method = method; self.scheme = scheme; self.host = host; self.port = port
        self.path = path; self.query = query; self.requestHeaders = requestHeaders
        self.requestBody = requestBody; self.statusCode = nil; self.responseHeaders = []
        self.responseBody = Data(); self.state = .pending; self.errorMessage = nil
        self.startedAt = startedAt; self.duration = nil; self.appliedMapLocalRuleName = nil
        self.appliedDelay = 0; self.isTunnelOnly = false; self.client = nil; self.isWebSocket = false
    }

    public var url: String {
        let defaultPort = (scheme == "https" ? 443 : 80)
        let hostPart = port == defaultPort ? host : "\(host):\(port)"
        return "\(scheme)://\(hostPart)\(path)" + (query.map { "?\($0)" } ?? "")
    }
    public func requestHeader(_ name: String) -> String? {
        requestHeaders.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    public func responseHeader(_ name: String) -> String? {
        responseHeaders.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    public var contentType: String? { responseHeader("Content-Type") }
    public var responseSize: Int { responseBody.count }
}

// MARK: - Rules

/// Matches a request. Empty / nil fields match anything. `*` wildcards are supported in host and path.
public struct RequestMatcher: Hashable, Sendable, Codable {
    public var scheme: String?     // nil = any
    public var host: String        // "api.example.com", "*.example.com", "" = any
    public var port: Int?          // nil = any
    public var path: String        // "/v1/users/*", "" = any (prefix match if no wildcard)
    public var method: String?     // nil = any
    public var queryContains: String?   // substring in query, nil = any
    public var app: String?        // client app name (e.g. "Rosie", "Safari"), wildcards ok, nil = any
    public init(scheme: String? = nil, host: String = "", port: Int? = nil, path: String = "",
                method: String? = nil, queryContains: String? = nil, app: String? = nil) {
        self.scheme = scheme; self.host = host; self.port = port; self.path = path
        self.method = method; self.queryContains = queryContains; self.app = app
    }
}

public extension RequestMatcher {
    /// "GET feed" — the method plus only the last path segment (wildcards and trailing slashes dropped).
    var defaultRuleName: String {
        let last = path.split(separator: "/").last.map { String($0).replacingOccurrences(of: "*", with: "") } ?? ""
        let tail = last.isEmpty ? (host.isEmpty ? "any" : host) : last
        return "\(method ?? "ANY") \(tail)"
    }
}

public extension MapLocalRule {
    /// Name followed by the mock reason when one is set.
    var title: String {
        let n = name.trimmingCharacters(in: .whitespaces).isEmpty ? matcher.defaultRuleName : name
        guard let r = reason?.trimmingCharacters(in: .whitespaces), !r.isEmpty else { return n }
        return "\(n) · \(r)"
    }
}

public struct MapLocalRule: Identifiable, Hashable, Sendable, Codable {
    public enum Source: Hashable, Sendable, Codable {
        case file(path: String)
        case inline(text: String)
    }
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var matcher: RequestMatcher
    public var source: Source
    public var statusCode: Int
    public var contentType: String?          // nil = infer from file extension, else application/json for inline
    public var extraHeaders: [HTTPHeader]
    public var delay: TimeInterval           // seconds, extra delay applied to this mapped response
    /// Remembered content of the source type that is not currently selected (so Inline ⇄ File doesn't lose work).
    public var stashedInline: String?
    public var stashedFile: String?
    /// Optional note on why the response is mocked, appended to the name ("GET me · Pro plan").
    public var reason: String?
    public init(id: UUID = UUID(), name: String = "New Map Local", isEnabled: Bool = true,
                matcher: RequestMatcher = RequestMatcher(), source: Source = .inline(text: "{\n  \n}"),
                statusCode: Int = 200, contentType: String? = nil, extraHeaders: [HTTPHeader] = [],
                delay: TimeInterval = 0) {
        self.id = id; self.name = name; self.isEnabled = isEnabled; self.matcher = matcher
        self.source = source; self.statusCode = statusCode; self.contentType = contentType
        self.extraHeaders = extraHeaders; self.delay = delay
    }
}

public struct DelayRule: Identifiable, Hashable, Sendable, Codable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var matcher: RequestMatcher
    public var delay: TimeInterval           // seconds
    public var jitter: TimeInterval          // +/- seconds random
    public init(id: UUID = UUID(), name: String = "New Delay", isEnabled: Bool = true,
                matcher: RequestMatcher = RequestMatcher(), delay: TimeInterval = 2, jitter: TimeInterval = 0) {
        self.id = id; self.name = name; self.isEnabled = isEnabled; self.matcher = matcher
        self.delay = delay; self.jitter = jitter
    }
}

/// Global network conditioner applied to every proxied (non-mapped and mapped) response.
public struct ThrottleProfile: Hashable, Sendable, Codable, Identifiable {
    public var id: String { name }
    public var name: String
    public var latency: TimeInterval         // seconds added before response
    public var downloadKbps: Int?            // nil = unlimited
    public init(name: String, latency: TimeInterval, downloadKbps: Int?) {
        self.name = name; self.latency = latency; self.downloadKbps = downloadKbps
    }
    public static let none = ThrottleProfile(name: "No Throttle", latency: 0, downloadKbps: nil)
    public static let presets: [ThrottleProfile] = [
        .none,
        ThrottleProfile(name: "Fast 4G", latency: 0.05, downloadKbps: 20_000),
        ThrottleProfile(name: "Slow 3G", latency: 0.4, downloadKbps: 400),
        ThrottleProfile(name: "Edge", latency: 0.8, downloadKbps: 240),
        ThrottleProfile(name: "Very Bad Network", latency: 2.0, downloadKbps: 50),
    ]
}

public struct RuleSet: Sendable, Codable, Equatable {
    public var mapLocal: [MapLocalRule] = []
    public var delays: [DelayRule] = []
    public var throttle: ThrottleProfile = .none
    /// Hosts that must NOT be decrypted (cert-pinned apps). Plain tunnel passthrough. Wildcards allowed.
    public var sslBypassHosts: [String] = []
    /// ONLY these hosts are decrypted and recorded. Everything else is tunnelled untouched and hidden.
    /// Empty = intercept nothing. Wildcards allowed ("*.example.com").
    public var includeHosts: [String] = []
    public init() {}

    private enum CodingKeys: String, CodingKey { case mapLocal, delays, throttle, sslBypassHosts, includeHosts }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mapLocal = try c.decodeIfPresent([MapLocalRule].self, forKey: .mapLocal) ?? []
        delays = try c.decodeIfPresent([DelayRule].self, forKey: .delays) ?? []
        throttle = try c.decodeIfPresent(ThrottleProfile.self, forKey: .throttle) ?? .none
        sslBypassHosts = try c.decodeIfPresent([String].self, forKey: .sslBypassHosts) ?? []
        includeHosts = try c.decodeIfPresent([String].self, forKey: .includeHosts) ?? []
    }
}

// MARK: - Engine events & status

public enum ProxyEvent: Sendable {
    case flowStarted(Flow)
    case flowUpdated(Flow)       // response headers/body, completion, failure — always full snapshot
    case wsMessage(flowID: UUID, message: WSMessage)
    case hostSeen(host: String, port: Int, client: ClientKey?)   // traffic to a host we are NOT proxying
}

public struct ProxyStatus: Sendable, Equatable {
    public var isRunning: Bool
    public var port: Int
    public var lanAddresses: [String]
    public var lastError: String?
    public init(isRunning: Bool = false, port: Int = 9090, lanAddresses: [String] = [], lastError: String? = nil) {
        self.isRunning = isRunning; self.port = port; self.lanAddresses = lanAddresses; self.lastError = lastError
    }
}

# Proxima contract (engine <-> UI)

Models live in Sources/ProximaCore/Models.swift (DONE, do not change signatures; additive changes OK).

## Engine owner: Sources/ProximaCore/** (everything except Models.swift edits)
Must provide, exactly:

```swift
public final class CertificateAuthority: @unchecked Sendable {
    public static let shared: CertificateAuthority
    public var caCertificatePEMURL: URL { get }   // ~/Library/Application Support/Proxima/ProximaCA.pem (created on first use)
    public var caCertificateDERURL: URL { get }   // .cer for devices
    public func ensureCA() throws
    public func trustInLoginKeychain() throws     // `security add-trusted-cert` (user prompt), throws on failure
    public var isTrustedInKeychain: Bool { get }
    public func installOnBootedSimulators() -> String   // runs `xcrun simctl keychain booted add-root-cert`, returns log
}

public final class RuleStore: @unchecked Sendable {      // thread-safe, persisted as JSON in Application Support
    public init()
    public var rules: RuleSet { get set }                // set persists + notifies
    public var onChange: (@Sendable (RuleSet) -> Void)?
}

public final class ProxyServer: @unchecked Sendable {
    public init(ruleStore: RuleStore)
    public var events: AsyncStream<ProxyEvent> { get }   // single consumer
    public func start(port: Int) async throws             // binds 0.0.0.0 so LAN devices work
    public func stop() async
    public var status: ProxyStatus { get }
}

public enum SystemProxy {  // macOS system proxy toggle (simulators follow it)
    public static func enable(port: Int) throws         // networksetup via osascript admin prompt, all active services
    public static func disable() throws
    public static var isEnabled: Bool { get }
}
public enum NetworkInfo { public static func lanIPv4Addresses() -> [String] }
```
Behaviours: HTTP forward proxy; CONNECT -> MITM TLS with per-host leaf certs signed by CA (SAN set), unless host matches sslBypassHosts (then raw tunnel, flow.isTunnelOnly=true);
HTTP/1.1 only (strip h2 ALPN); gzip/deflate/br response bodies decoded for storing in Flow when possible but forwarded untouched; bodies capped at 10MB stored;
Map Local checked BEFORE contacting upstream (first enabled matching rule wins; file re-read on each hit); then delays: rule delay + throttle latency + bandwidth pacing;
Also serve `http://proxima.local/cert` ... actually: requests to host `proxima.it` or direct hits on proxy port with path /cert return the CA .cer (so a device can open http://<mac-ip>:<port>/cert).
Emit ProxyEvent for every flow. No unit tests (house rule).

## UI owner: Sources/Proxima/** — SwiftUI macOS app (entry `ProximaApp.swift`), only uses the API above.

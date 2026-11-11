import Foundation
import Crypto
import X509
import SwiftASN1
import NIOSSL

public final class CertificateAuthority: @unchecked Sendable {
    public static let shared = CertificateAuthority()

    private let lock = NSLock()
    private var caKey: P256.Signing.PrivateKey?
    private var caCert: Certificate?
    private var contextCache: [String: NIOSSLContext] = [:]
    public let directory: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("Proxima", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public var caCertificatePEMURL: URL { directory.appendingPathComponent("ProximaCA.pem") }
    public var caCertificateDERURL: URL { directory.appendingPathComponent("ProximaCA.cer") }
    private var keyURL: URL { directory.appendingPathComponent("ProximaCA.key.pem") }

    private static func der(_ cert: Certificate) throws -> [UInt8] {
        var s = DER.Serializer()
        try s.serialize(cert)
        return s.serializedBytes
    }

    public func ensureCA() throws {
        lock.lock(); defer { lock.unlock() }
        if caCert != nil { return }
        if let pem = try? String(contentsOf: caCertificatePEMURL, encoding: .utf8),
           let keyPEM = try? String(contentsOf: keyURL, encoding: .utf8),
           let cert = try? Certificate(pemEncoded: pem),
           let key = try? P256.Signing.PrivateKey(pemRepresentation: keyPEM),
           cert.publicKey == Certificate.PublicKey(key.publicKey),
           cert.notValidAfter > Date().addingTimeInterval(86_400 * 30) {
            caKey = key; caCert = cert
            if !FileManager.default.fileExists(atPath: caCertificateDERURL.path) {
                try Data(Self.der(cert)).write(to: caCertificateDERURL)
            }
            return
        }
        let key = P256.Signing.PrivateKey()
        let pub = Certificate.PublicKey(key.publicKey)
        let name = try DistinguishedName {
            CommonName("Proxima Root CA")
            OrganizationName("Proxima")
        }
        let cert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: pub,
            notValidBefore: Date().addingTimeInterval(-86_400),
            notValidAfter: Date().addingTimeInterval(86_400 * 3650),
            issuer: name, subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                Critical(KeyUsage(keyCertSign: true, cRLSign: true))
                SubjectKeyIdentifier(hash: pub)
            },
            issuerPrivateKey: Certificate.PrivateKey(key))
        try cert.serializeAsPEM().pemString.write(to: caCertificatePEMURL, atomically: true, encoding: .utf8)
        try key.pemRepresentation.write(to: keyURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        try Data(Self.der(cert)).write(to: caCertificateDERURL)
        caKey = key; caCert = cert
        contextCache.removeAll()
    }

    /// TLS server context presenting a leaf certificate for `host`, signed by the Proxima CA.
    func sslContext(for host: String) throws -> NIOSSLContext {
        try ensureCA()
        lock.lock(); defer { lock.unlock() }
        let cacheKey = host.lowercased()
        if let c = contextCache[cacheKey] { return c }
        guard let caKey, let caCert else { throw NSError(domain: "Proxima", code: 1, userInfo: [NSLocalizedDescriptionKey: "CA unavailable"]) }

        let leafKey = P256.Signing.PrivateKey()
        let pub = Certificate.PublicKey(leafKey.publicKey)
        let subject = try DistinguishedName { CommonName(String(host.prefix(60))) }

        let san: GeneralName
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            san = .ipAddress(ASN1OctetString(contentBytes: ArraySlice(withUnsafeBytes(of: &v4) { Array($0) })))
        } else if inet_pton(AF_INET6, host, &v6) == 1 {
            san = .ipAddress(ASN1OctetString(contentBytes: ArraySlice(withUnsafeBytes(of: &v6) { Array($0) })))
        } else {
            san = .dnsName(host)
        }

        let ski = SubjectKeyIdentifier(hash: Certificate.PublicKey(caKey.publicKey))
        let cert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: pub,
            notValidBefore: Date().addingTimeInterval(-86_400),
            notValidAfter: Date().addingTimeInterval(86_400 * 365),
            issuer: caCert.subject, subject: subject,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames([san])
                AuthorityKeyIdentifier(keyIdentifier: ski.keyIdentifier)
            },
            issuerPrivateKey: Certificate.PrivateKey(caKey))

        let nioCert = try NIOSSLCertificate(bytes: Self.der(cert), format: .der)
        let nioKey = try NIOSSLPrivateKey(bytes: Array(leafKey.derRepresentation), format: .der)
        var config = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(nioCert)], privateKey: .privateKey(nioKey))
        config.applicationProtocols = ["http/1.1"]
        config.minimumTLSVersion = .tlsv12
        let ctx = try NIOSSLContext(configuration: config)
        contextCache[cacheKey] = ctx
        return ctx
    }

    func caDER() -> Data? { try? Data(contentsOf: caCertificateDERURL) }
    func caPEM() -> Data? { try? Data(contentsOf: caCertificatePEMURL) }

    // MARK: Trust helpers

    public func trustInLoginKeychain() throws {
        try ensureCA()
        let keychain = NSHomeDirectory() + "/Library/Keychains/login.keychain-db"
        let r = Shell.run("/usr/bin/security", ["add-trusted-cert", "-r", "trustRoot", "-k", keychain, caCertificatePEMURL.path])
        if r.status != 0 {
            throw NSError(domain: "Proxima", code: Int(r.status),
                          userInfo: [NSLocalizedDescriptionKey: r.err.isEmpty ? "security exited with \(r.status)" : r.err])
        }
    }

    public var isTrustedInKeychain: Bool {
        guard (try? ensureCA()) != nil else { return false }
        return Shell.run("/usr/bin/security", ["verify-cert", "-c", caCertificatePEMURL.path]).status == 0
    }

    public func installOnBootedSimulators() -> String {
        guard (try? ensureCA()) != nil else { return "Could not create the Proxima CA." }
        let r = Shell.run("/usr/bin/xcrun", ["simctl", "keychain", "booted", "add-root-cert", caCertificatePEMURL.path])
        if r.status == 0 { return "Proxima CA installed on all booted simulators. Restart the app under test if it was already running." }
        return "simctl failed (\(r.status)): \(r.err.isEmpty ? r.out : r.err)"
    }
}

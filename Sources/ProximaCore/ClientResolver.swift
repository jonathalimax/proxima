import Foundation
import NIOCore
import Darwin

/// Works out which app / simulator / device a proxied connection belongs to.
final class ClientResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [Int: (key: ClientKey, at: Date)] = [:]
    private var waiting: [Int: [CheckedContinuation<ClientKey?, Never>]] = [:]
    private var simNames: [String: String] = [:]
    private var simFetched = Date.distantPast

    func resolve(remote: SocketAddress?, userAgent: String?) async -> ClientKey {
        let ua = Self.appFromUA(userAgent)
        guard let remote, let ip = remote.ipAddress, let port = remote.port else {
            return ClientKey(kind: .mac, device: "This Mac", app: ua ?? "Unknown")
        }
        if ip == "127.0.0.1" || ip == "::1" {
            if let k = await lookup(port: port) { return k }
            return ClientKey(kind: .mac, device: "This Mac", app: ua ?? "Unknown")
        }
        return ClientKey(kind: .device, device: ip, app: ua ?? "Unknown app")
    }

    // MARK: process lookup (loopback clients)

    private func lookup(port: Int) async -> ClientKey? {
        lock.lock()
        if let c = cache[port], Date().timeIntervalSince(c.at) < 30 { lock.unlock(); return c.key }
        lock.unlock()
        return await withCheckedContinuation { (cont: CheckedContinuation<ClientKey?, Never>) in
            lock.lock()
            if waiting[port] != nil { waiting[port]!.append(cont); lock.unlock(); return }
            waiting[port] = [cont]
            lock.unlock()
            DispatchQueue.global(qos: .userInitiated).async {
                let key = self.blockingLookup(port: port)
                self.lock.lock()
                if let key { self.cache[port] = (key, Date()) }
                if self.cache.count > 2000 { self.cache = self.cache.filter { Date().timeIntervalSince($0.value.at) < 30 } }
                let ws = self.waiting.removeValue(forKey: port) ?? []
                self.lock.unlock()
                for w in ws { w.resume(returning: key) }
            }
        }
    }

    private func blockingLookup(port: Int) -> ClientKey? {
        let r = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-Fp"])
        let me = getpid()
        for line in r.out.split(separator: "\n") where line.hasPrefix("p") {
            guard let pid = Int32(line.dropFirst()), pid != me else { continue }
            var buf = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
                return describe(path: String(cString: buf))
            }
        }
        return nil
    }

    private func describe(path: String) -> ClientKey {
        let app = Self.appName(path)
        if let r = path.range(of: "CoreSimulator/Devices/") {
            let udid = String(path[r.upperBound...].prefix(36))
            return ClientKey(kind: .simulator, device: simName(udid) ?? "iOS Simulator", app: app)
        }
        if path.contains("CoreSimulator/") { return ClientKey(kind: .simulator, device: "iOS Simulator", app: app) }
        return ClientKey(kind: .mac, device: "This Mac", app: app)
    }

    static func appName(_ path: String) -> String {
        if path.contains("WebKit.Networking") { return "Safari (WebKit)" }
        let parts = path.split(separator: "/").map(String.init)
        if let a = parts.first(where: { $0.hasSuffix(".app") }) { return String(a.dropLast(4)) }
        return parts.last ?? "Unknown"
    }

    static func appFromUA(_ ua: String?) -> String? {
        guard let ua, !ua.isEmpty, !ua.hasPrefix("Mozilla") else { return nil }
        let token = ua.split(whereSeparator: { $0 == "/" || $0 == " " }).first.map(String.init) ?? ""
        let name = token.removingPercentEncoding ?? token
        return name.isEmpty ? nil : name
    }

    private func simName(_ udid: String) -> String? {
        lock.lock()
        if let n = simNames[udid] { lock.unlock(); return n }
        let stale = Date().timeIntervalSince(simFetched) > 10
        if stale { simFetched = Date() }
        lock.unlock()
        guard stale else { return nil }
        let r = Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"])
        guard let obj = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
              let devices = obj["devices"] as? [String: [[String: Any]]] else { return nil }
        lock.lock(); defer { lock.unlock() }
        for (_, list) in devices { for d in list {
            if let u = d["udid"] as? String, let n = d["name"] as? String { simNames[u.uppercased()] = n; simNames[u] = n }
        } }
        return simNames[udid] ?? simNames[udid.uppercased()]
    }
}

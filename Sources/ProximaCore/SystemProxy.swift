import Foundation
import Darwin

public enum NetworkInfo {
    public static func lanIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            guard let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(p.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: p.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if !ip.hasPrefix("169.254.") { result.append(ip) }
            }
        }
        return result
    }
}

public enum SystemProxy {
    private static let ns = "/usr/sbin/networksetup"

    private static func services() -> [String] {
        Shell.run(ns, ["-listallnetworkservices"]).out
            .split(separator: "\n").map(String.init)
            .filter { !$0.hasPrefix("*") && !$0.contains("asterisk") && !$0.isEmpty }
    }

    private static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func runAdmin(_ commands: [String]) throws {
        let script = commands.joined(separator: "; ")
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let r = Shell.run("/usr/bin/osascript", ["-e", "do shell script \"\(escaped)\" with administrator privileges"])
        if r.status != 0 {
            throw NSError(domain: "Proxima", code: Int(r.status),
                          userInfo: [NSLocalizedDescriptionKey: r.err.isEmpty ? "Could not change system proxy" : r.err.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
    }

    public static func enable(port: Int) throws {
        var cmds: [String] = []
        for s in services() {
            cmds.append("\(ns) -setwebproxy \(q(s)) 127.0.0.1 \(port)")
            cmds.append("\(ns) -setsecurewebproxy \(q(s)) 127.0.0.1 \(port)")
            cmds.append("\(ns) -setwebproxystate \(q(s)) on")
            cmds.append("\(ns) -setsecurewebproxystate \(q(s)) on")
        }
        if !cmds.isEmpty { try runAdmin(cmds) }
    }

    public static func disable() throws {
        var cmds: [String] = []
        for s in services() {
            cmds.append("\(ns) -setwebproxystate \(q(s)) off")
            cmds.append("\(ns) -setsecurewebproxystate \(q(s)) off")
        }
        if !cmds.isEmpty { try runAdmin(cmds) }
    }

    /// True only when the system proxy points at 127.0.0.1:<port> (not another tool's proxy).
    public static func isEnabled(port: Int) -> Bool {
        for s in services() {
            let out = Shell.run(ns, ["-getwebproxy", s]).out
            if out.contains("Enabled: Yes") && out.contains("Server: 127.0.0.1") && out.contains("Port: \(port)") { return true }
        }
        return false
    }

    public static var isEnabled: Bool {
        for s in services() {
            for flag in ["-getwebproxy", "-getsecurewebproxy"] {
                let out = Shell.run(ns, [flag, s]).out
                if out.contains("Enabled: Yes") && out.contains("Server: 127.0.0.1") { return true }
            }
        }
        return false
    }
}

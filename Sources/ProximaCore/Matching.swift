import Foundation

enum Glob {
    /// `*` = any sequence, `?` = any single character.
    static func match(_ pattern: String, _ text: String, caseInsensitive: Bool = true) -> Bool {
        let p = Array(caseInsensitive ? pattern.lowercased() : pattern)
        let t = Array(caseInsensitive ? text.lowercased() : text)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) { pi += 1; ti += 1 }
            else if pi < p.count && p[pi] == "*" { star = pi; mark = ti; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; ti = mark }
            else { return false }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    static func hostMatches(_ pattern: String, _ host: String) -> Bool {
        var pat = pattern.trimmingCharacters(in: .whitespaces)
        if let r = pat.range(of: #":\d+$"#, options: .regularExpression) { pat.removeSubrange(r) }   // "host:443" → "host"
        if pat.isEmpty { return true }
        if match(pat, host) { return true }
        if pat.hasPrefix("*.") { return host.lowercased() == String(pat.dropFirst(2)).lowercased() }
        return false
    }
}

extension RequestMatcher {
    public func matches(scheme reqScheme: String, host: String, port: Int, path: String,
                        method: String, query: String?, app: String? = nil) -> Bool {
        if let s = scheme, !s.isEmpty, s.caseInsensitiveCompare(reqScheme) != .orderedSame { return false }
        if !Glob.hostMatches(self.host, host) { return false }
        if let p = self.port, p != port { return false }
        if !self.path.isEmpty {
            if self.path.contains("*") || self.path.contains("?") {
                if !Glob.match(self.path, path, caseInsensitive: false) { return false }
            } else if !path.hasPrefix(self.path) { return false }
        }
        if let m = self.method, !m.isEmpty, m.caseInsensitiveCompare(method) != .orderedSame { return false }
        if let q = queryContains, !q.isEmpty, !(query ?? "").contains(q) { return false }
        if let a = self.app, !a.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let app else { return false }
            if !Glob.match(a.trimmingCharacters(in: .whitespaces), app) && !app.lowercased().contains(a.lowercased()) { return false }
        }
        return true
    }
}

enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String]) -> (status: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let o = Pipe(), e = Pipe()
        p.standardOutput = o; p.standardError = e
        do { try p.run() } catch { return (-1, "", "\(error)") }
        let od = o.fileHandleForReading.readDataToEndOfFile()
        let ed = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: od, as: UTF8.self), String(decoding: ed, as: UTF8.self))
    }
}

public extension RuleSet {
    /// Whether `host` is on the Proxied Domains list (wildcards allowed).
    func isIncluded(_ host: String) -> Bool {
        includeHosts.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty && Glob.hostMatches($0, host) }
    }
}

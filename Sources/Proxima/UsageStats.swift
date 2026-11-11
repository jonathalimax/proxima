import Foundation
import ServiceManagement

struct DayStats: Codable, Equatable {
    var requests = 0
    var mapLocal = 0
    var delayed = 0
    var errors = 0
}

/// Local-only usage counters: "how many times was Proxima useful". Never leaves the Mac.
struct UsageStats: Codable {
    var firstUse = Date()
    var launches = 0
    var totalRequests = 0
    var mapLocalServed = 0          // responses answered from a Map Local rule instead of the server
    var delayedRequests = 0         // requests slowed by a delay rule / throttle
    var delaySecondsInjected: Double = 0
    var errorsCaught = 0            // failed requests or HTTP 4xx/5xx that were visible in Traffic
    var rulesCreated = 0
    var domainsProxied = 0
    var tipsRead = 0
    var daily: [String: DayStats] = [:]

    /// Each time Proxima changed or revealed something while you debugged.
    var assists: Int { mapLocalServed + delayedRequests + errorsCaught }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case firstUse, launches, totalRequests, mapLocalServed, delayedRequests, delaySecondsInjected
        case errorsCaught, rulesCreated, domainsProxied, tipsRead, daily
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        firstUse = try c.decodeIfPresent(Date.self, forKey: .firstUse) ?? Date()
        launches = try c.decodeIfPresent(Int.self, forKey: .launches) ?? 0
        totalRequests = try c.decodeIfPresent(Int.self, forKey: .totalRequests) ?? 0
        mapLocalServed = try c.decodeIfPresent(Int.self, forKey: .mapLocalServed) ?? 0
        delayedRequests = try c.decodeIfPresent(Int.self, forKey: .delayedRequests) ?? 0
        delaySecondsInjected = try c.decodeIfPresent(Double.self, forKey: .delaySecondsInjected) ?? 0
        errorsCaught = try c.decodeIfPresent(Int.self, forKey: .errorsCaught) ?? 0
        rulesCreated = try c.decodeIfPresent(Int.self, forKey: .rulesCreated) ?? 0
        domainsProxied = try c.decodeIfPresent(Int.self, forKey: .domainsProxied) ?? 0
        tipsRead = try c.decodeIfPresent(Int.self, forKey: .tipsRead) ?? 0
        daily = try c.decodeIfPresent([String: DayStats].self, forKey: .daily) ?? [:]
    }

    // MARK: persistence

    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Proxima", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("stats.json")
    }
    static func load() -> UsageStats {
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(UsageStats.self, from: d) else { return UsageStats() }
        return s
    }
    func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        if let d = try? enc.encode(self) { try? d.write(to: Self.url, options: .atomic) }
    }

    // MARK: days

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    static func dayKey(_ date: Date = Date()) -> String { dayFormatter.string(from: date) }
    var today: DayStats { daily[Self.dayKey()] ?? DayStats() }

    mutating func updateToday(_ change: (inout DayStats) -> Void) {
        var d = daily[Self.dayKey()] ?? DayStats()
        change(&d)
        daily[Self.dayKey()] = d
        if daily.count > 90 {   // keep ~3 months
            for k in daily.keys.sorted().dropLast(90) { daily[k] = nil }
        }
    }

    /// Oldest → newest, always `days` entries.
    func lastDays(_ days: Int = 7) -> [(date: Date, stats: DayStats)] {
        let cal = Calendar.current
        return (0..<days).reversed().compactMap { offset in
            guard let date = cal.date(byAdding: .day, value: -offset, to: Date()) else { return nil }
            return (date, daily[Self.dayKey(date)] ?? DayStats())
        }
    }

    var summaryForPrompt: String {
        let mins = Int(delaySecondsInjected / 60)
        return "Map Local responses served: \(mapLocalServed); requests slowed to test slow networks: \(delayedRequests) (\(mins) min of simulated waiting); failing requests spotted: \(errorsCaught); rules created: \(rulesCreated); domains proxied: \(domainsProxied); requests inspected: \(totalRequests)."
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

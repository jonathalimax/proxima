import Foundation

public final class RuleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var _rules = RuleSet()
    private let fileURL: URL
    public var onChange: (@Sendable (RuleSet) -> Void)?

    public init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Proxima", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("rules.json")
        if let data = try? Data(contentsOf: fileURL), let decoded = try? JSONDecoder().decode(RuleSet.self, from: data) {
            _rules = decoded
        }
    }

    public var rules: RuleSet {
        get { lock.lock(); defer { lock.unlock() }; return _rules }
        set {
            lock.lock(); _rules = newValue; lock.unlock()
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(newValue) { try? data.write(to: fileURL, options: .atomic) }
            onChange?(newValue)
        }
    }
}

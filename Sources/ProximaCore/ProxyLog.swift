import Foundation

/// Tiny append-only diagnostic log at ~/Library/Application Support/Proxima/proxy.log
enum ProxyLog {
    private static let lock = NSLock()
    private static let url: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Proxima", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let u = d.appendingPathComponent("proxy.log")
        if let size = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 2_000_000 { try? FileManager.default.removeItem(at: u) }
        return u
    }()
    static func write(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
    }
}

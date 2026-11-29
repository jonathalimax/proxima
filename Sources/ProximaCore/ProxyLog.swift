import Foundation

/// Tiny append-only diagnostic log at ~/Library/Application Support/Proxima/proxy.log
public enum ProxyLog {
    private static let lock = NSLock()
    private static let url: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Proxima", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let u = d.appendingPathComponent("proxy.log")
        if let size = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 2_000_000 {
            let old = d.appendingPathComponent("proxy.log.1")   // keep the previous run's log for post-mortems
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: u, to: old)
        }
        return u
    }()
    public static func write(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
    }

    private static var signalSources: [DispatchSourceSignal] = []

    /// Call once at launch. A default SIGPIPE (write to a closed pipe/socket) kills the process silently, with no
    /// crash report, so ignore it. Also records why the process ends (signal or normal exit) in the log.
    public static func installProcessDiagnostics() {
        signal(SIGPIPE, SIG_IGN)
        write("---- launch pid=\(getpid()) ----")
        atexit { ProxyLog.write("exit (atexit) pid=\(getpid())") }
        for sig in [SIGTERM, SIGHUP, SIGINT, SIGQUIT, SIGUSR1] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            src.setEventHandler {
                ProxyLog.write("received signal \(sig) (\(String(cString: strsignal(sig)))), exiting")
                signal(sig, SIG_DFL); raise(sig)
            }
            src.resume()
            signalSources.append(src)
        }
    }
}

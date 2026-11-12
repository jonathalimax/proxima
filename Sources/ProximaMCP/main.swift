// proxima-mcp: stdio ↔ HTTP bridge for Proxima's MCP server.
//
// MCP clients (Claude Code, Codex, Claude Desktop, …) launch this binary and talk newline-delimited JSON-RPC over
// stdin/stdout. Every message is forwarded to the running app at http://127.0.0.1:8898/mcp. If the app is not open,
// the bridge launches the bundle it lives in and waits for it.
import Foundation

let endpoint = URL(string: "http://127.0.0.1:8898/mcp")!
let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 60
    c.connectionProxyDictionary = [:]          // never route through the system proxy (which may be Proxima itself)
    return URLSession(configuration: c)
}()

func log(_ s: String) { FileHandle.standardError.write(Data("proxima-mcp: \(s)\n".utf8)) }

/// POSTs one JSON-RPC payload. Returns (status, body), or nil when the app is unreachable.
func post(_ body: Data) -> (Int, Data)? {
    var req = URLRequest(url: endpoint)
    req.httpMethod = "POST"
    req.httpBody = body
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    let done = DispatchSemaphore(value: 0)
    var result: (Int, Data)?
    session.dataTask(with: req) { data, resp, _ in
        if let http = resp as? HTTPURLResponse { result = (http.statusCode, data ?? Data()) }
        done.signal()
    }.resume()
    done.wait()
    return result
}

/// Opens the Proxima.app this binary is bundled in (…/Proxima.app/Contents/MacOS/proxima-mcp), in the background.
func launchApp() {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard app.pathExtension == "app" else { return }
    log("Proxima is not running, launching \(app.path)")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-g", app.path]
    try? p.run()
    p.waitUntilExit()
}

var launched = false
func forward(_ body: Data) -> (Int, Data)? {
    if let r = post(body) { return r }
    if !launched { launched = true; launchApp() }
    for _ in 0..<40 {                          // up to ~10 s for the app to come up
        usleep(250_000)
        if let r = post(body) { return r }
    }
    return nil
}

func emit(_ obj: Any) {
    guard var out = try? JSONSerialization.data(withJSONObject: obj) else { return }
    out.append(0x0A)
    FileHandle.standardOutput.write(out)
}

func fail(_ message: Any, _ text: String) {
    let msgs = (message as? [[String: Any]]) ?? ((message as? [String: Any]).map { [$0] } ?? [])
    for m in msgs {
        guard let id = m["id"], !(id is NSNull) else { continue }      // notifications get no reply
        emit(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": text]])
    }
}

while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
    guard let message = try? JSONSerialization.jsonObject(with: data) else {
        emit(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        continue
    }
    guard let (status, body) = forward(data) else {
        fail(message, "Proxima is not running. Open the Proxima app and try again.")
        continue
    }
    if body.isEmpty { continue }               // 202: notification accepted
    if let obj = try? JSONSerialization.jsonObject(with: body) {
        emit(obj)                              // re-serialised so it is always a single line
    } else {
        fail(message, "Proxima returned HTTP \(status)")
    }
}

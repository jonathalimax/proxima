import Foundation

/// Streams an upstream response: head first, then body chunks as they arrive (SSE / long-poll safe).
final class StreamingFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var headContinuation: CheckedContinuation<HTTPURLResponse, Error>?
    private var headResolved = false
    private var task: URLSessionDataTask?
    private var chunkContinuation: AsyncThrowingStream<Data, Error>.Continuation!
    let chunks: AsyncThrowingStream<Data, Error>

    override init() {
        var c: AsyncThrowingStream<Data, Error>.Continuation!
        chunks = AsyncThrowingStream(bufferingPolicy: .unbounded) { c = $0 }
        super.init()
        chunkContinuation = c
    }

    /// Starts the request and waits for the response head.
    func start(session: URLSession, request: URLRequest) async throws -> HTTPURLResponse {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<HTTPURLResponse, Error>) in
            lock.lock(); headContinuation = cont; lock.unlock()
            let t = session.dataTask(with: request)
            t.delegate = self
            lock.lock(); task = t; lock.unlock()
            t.resume()
            session.finishTasksAndInvalidate()   // per-request session: release it once this task finishes
        }
    }

    func cancel() { lock.lock(); let t = task; lock.unlock(); t?.cancel() }

    private func resolveHead(_ result: Result<HTTPURLResponse, Error>) {
        lock.lock()
        let cont = headResolved ? nil : headContinuation
        headResolved = true; headContinuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse { resolveHead(.success(http)); completionHandler(.allow) }
        else { resolveHead(.failure(URLError(.badServerResponse))); completionHandler(.cancel) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        chunkContinuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { resolveHead(.failure(error)); chunkContinuation.finish(throwing: error) }
        else { chunkContinuation.finish() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

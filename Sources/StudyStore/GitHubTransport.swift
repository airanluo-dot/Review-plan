import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One ephemeral session per snapshot. Serial requests reuse the TLS connection and respect
/// GitHub's secondary rate limits. No callback may redirect the bearer token to another URL.
final class GitHubTransport: Sendable {
    private let session: URLSession
    private let receiver = Receiver()

    init(protocolClasses: [URLProtocol.Type]? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        if let protocolClasses { config.protocolClasses = protocolClasses }
        session = URLSession(configuration: config, delegate: receiver, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func get(_ request: URLRequest, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        let task = session.dataTask(with: request)
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.start(task, limit: limit, continuation: continuation)
            }
        } onCancel: {
            self.receiver.cancel(task)
        }
        try Task.checkCancellation()
        return result
    }

    // The delegate's callbacks and cancellation may race. The lock guards every access to
    // pending, including handing the continuation to exactly one terminal event.
    final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct Transfer {
            let limit: Int
            let continuation: CheckedContinuation<Data, Error>
            var validated = false
            var data = Data()
        }
        private let lock = NSLock()
        private var pending = [Int: Transfer]()

        func start(_ task: URLSessionDataTask, limit: Int, continuation: CheckedContinuation<Data, Error>) {
            lock.withLock { pending[task.taskIdentifier] = Transfer(limit: limit, continuation: continuation) }
            // Cancellation could have arrived before registration.
            if Task.isCancelled { cancel(task) } else { task.resume() }
        }

        func cancel(_ task: URLSessionTask) {
            finish(task, error: CancellationError())
            task.cancel()
        }

        private func finish(_ task: URLSessionTask, error: Error? = nil) {
            guard let transfer = lock.withLock({ pending.removeValue(forKey: task.taskIdentifier) }) else { return }
            if let error {
                transfer.continuation.resume(throwing: error)
            } else if !transfer.validated {
                transfer.continuation.resume(throwing: GitHubError.malformed)
            } else {
                transfer.continuation.resume(returning: transfer.data)
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
            finish(task, error: GitHubError.redirect)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let error: GitHubError? = lock.withLock {
                guard let http = response as? HTTPURLResponse, http.url == dataTask.originalRequest?.url,
                    let limit = pending[dataTask.taskIdentifier]?.limit
                else { return .malformed }
                switch http.statusCode {
                case 200: break
                case 300...399: return .redirect
                case 429: return .rateLimited
                case 403
                where http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                    || http.value(forHTTPHeaderField: "Retry-After") != nil:
                    return .rateLimited
                case 401, 403: return .unauthorized
                case 404, 409, 422: return .unavailable
                default: return .http(http.statusCode)
                }
                guard http.expectedContentLength <= Int64(limit) else { return .tooLarge }
                pending[dataTask.taskIdentifier]?.validated = true
                return nil
            }
            if let error { finish(dataTask, error: error) }
            completionHandler(error == nil ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let identifier = dataTask.taskIdentifier
            let withinLimit = lock.withLock {
                guard let limit = pending[identifier]?.limit, let used = pending[identifier]?.data.count,
                    pending[identifier]?.validated == true, data.count <= limit - used
                else { return false }
                pending[identifier]?.data.append(data)
                return true
            }
            if !withinLimit {
                finish(dataTask, error: GitHubError.tooLarge)
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { finish(task); return }
            let offline = (error as? URLError)?.code == .notConnectedToInternet
            finish(task, error: offline ? GitHubError.offline : GitHubError.network)
        }
    }
}

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// URLProtocol fixtures exercise the same receiver and disk writes as production.
/// No protocol option or per-vault setting can replace a production endpoint.
struct CloudResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let data: Data

    init(status: Int, headers: [String: String] = [:], data: Data = Data()) {
        self.status = status
        self.headers = headers
        self.data = data
    }

    func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw CloudTransportError.invalidResponse }
    }

    var message: String {
        // Classification only. Never return GitHub's raw response in an error.
        struct Reason: Decodable { let message: String }
        return (try? decode(Reason.self).message.lowercased()) ?? ""
    }
}

enum CloudSink: Sendable {
    case bytes(Int)
    case object(destination: URL, size: Int64, oid: String, git: Bool)
    /// Inclusive byte range. Size is the complete object's length. The caller
    /// verifies the final Git/LFS digest after all pieces have been assembled.
    case range(destination: URL, start: Int64, end: Int64, size: Int64)
}

protocol CloudWire: Sendable {
    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse
}

/// The delegate consumes the network stream directly. URLSession.downloadTask
/// would materialize a second copy outside the selected library's staging area.
final class CloudURLSession: CloudWire {
    private let session: URLSession
    private let receiver: CloudReceiver

    init(protocolClasses: [URLProtocol.Type]? = nil, inspectUpdateRedirects: Bool = false, localModel: Bool = false)
    {
        receiver = CloudReceiver(inspectUpdateRedirects: inspectUpdateRedirects)
        let configuration = URLSessionConfiguration.ephemeral
        // Numeric loopback must remain on this Mac, including when the user has
        // configured a system HTTP proxy. Other clients keep their normal routing.
        if localModel { configuration.connectionProxyDictionary = [:] }
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 3 * 60 * 60
        // Account lanes keep the GitHub API at four reads. The global
        // downloader below that ceiling separately governs signed object URLs.
        configuration.httpMaximumConnectionsPerHost = 256
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        try Task.checkCancellation()
        let task: URLSessionDataTask
        if let upload {
            task = session.uploadTask(with: request, fromFile: upload)
        } else {
            task = session.dataTask(with: request)
        }
        return try await receiver.run(task, sink: sink)
    }
}

/// Every callback and cancellation can race; the lock owns continuations,
/// transfer state and access to staging descriptors until the terminal event.
final class CloudReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let inspectUpdateRedirects: Bool

    init(inspectUpdateRedirects: Bool = false) {
        self.inspectUpdateRedirects = inspectUpdateRedirects
        super.init()
    }

    /// After removal from pending, the caller is the sole owner of the
    /// finished writer. Disk installation follows the bandwidth/cancel check.
    private struct Completed: @unchecked Sendable {
        let response: CloudResponse
        let writer: (any DownloadStreamWriter)?
    }

    private final class Transfer {
        let sink: CloudSink
        let flow = AcceleratedDownload.flow
        var sliceRemaining: Int64?
        var startedFlow = false
        let continuation: CheckedContinuation<Completed, Error>
        var response: HTTPURLResponse?
        var object: (any DownloadStreamWriter)?
        var limit = 0
        var data = Data()

        init(_ sink: CloudSink, _ continuation: CheckedContinuation<Completed, Error>) {
            self.sink = sink
            self.continuation = continuation
        }

        func receive(_ http: HTTPURLResponse, head: Bool) throws {
            guard response == nil else { throw CloudTransportError.invalidResponse }
            if (300..<400).contains(http.statusCode), http.statusCode != 304 {
                throw CloudTransportError.unsafeRoute
            }
            response = http
            if !(200..<300).contains(http.statusCode) {
                // Bound error bodies. We only need the status and a few rate,
                // permission and provider error categories.
                limit = 64 << 10
                return
            }
            if head { return }
            switch sink {
            case .bytes(let bytes):
                guard bytes >= 0, http.expectedContentLength <= Int64(bytes) else {
                    throw CloudTransportError.capacity
                }
                limit = bytes
            case .range(let destination, let start, let end, let size):
                let declared = http.value(forHTTPHeaderField: "Content-Range")?.lowercased()
                let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
                if http.statusCode == 200 {
                    // An ignored 0–0 probe with a trusted full length is
                    // already a complete sequential GET. A live slice or
                    // resumed request never gets this fallback capability.
                    guard start == 0, end == 0, let fallback = flow?.fallback,
                        http.expectedContentLength == size, declared == nil, encoding == "identity"
                    else { return }
                    object = try writer(
                        http, destination: fallback.output, size: size, oid: fallback.oid, git: fallback.git,
                        locked: true)
                    break
                }
                guard start >= 0, end >= start, end < size, http.statusCode == 206,
                    declared == "bytes \(start)-\(end)/\(size)", encoding == "identity",
                    http.expectedContentLength < 0 || http.expectedContentLength == end - start + 1
                else { throw CloudTransportError.invalidObject }
                if flow?.isSlice == true {
                    sliceRemaining = end - start + 1
                } else {
                    object = try CloudObjectWriter(
                        destination: destination, size: end - start + 1, oid: nil, git: false)
                }
            case .object(let destination, let size, let oid, let git):
                guard http.statusCode == 200,
                    http.value(forHTTPHeaderField: "Content-Range") == nil,
                    http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity" == "identity",
                    http.expectedContentLength < 0 || http.expectedContentLength == size
                else { throw CloudTransportError.invalidObject }
                object = try writer(
                    http, destination: destination, size: size, oid: oid, git: git,
                    locked: flow?.ownsStagingLease == true)
            }
            try flow?.begin(http)
            startedFlow = true
        }

        private func writer(
            _ response: HTTPURLResponse, destination: URL, size: Int64, oid: String, git: Bool, locked: Bool
        ) throws -> any DownloadStreamWriter {
            if size > 0, let tag = HTTPResumeMetadata.strongETag(response.value(forHTTPHeaderField: "ETag")) {
                return try DownloadSequentialPrefix(
                    output: destination, size: size, oid: oid, git: git, tag: tag, locked: locked)
            }
            return try CloudObjectWriter(destination: destination, size: size, oid: oid, git: git)
        }

        func receive(_ bytes: Data, task: URLSessionDataTask) throws {
            guard let response else { throw CloudTransportError.invalidResponse }
            if !(200..<300).contains(response.statusCode) {
                data.append(bytes.prefix(limit - data.count))
                return
            }
            if let remaining = sliceRemaining {
                guard bytes.count <= remaining else { throw CloudTransportError.invalidObject }
                sliceRemaining = remaining - Int64(bytes.count)
            } else if let object {
                try object.append(bytes)
            } else {
                guard bytes.count <= limit - data.count else { throw CloudTransportError.capacity }
                data.append(bytes)
            }
            try flow?.consume(bytes, task: task)
        }

        func finish() throws -> CloudResponse {
            guard let response else { throw CloudTransportError.invalidResponse }
            if let sliceRemaining, sliceRemaining != 0 { throw CloudTransportError.invalidObject }
            var headers: [String: String] = [:]
            for key in [
                "etag", "retry-after", "x-ratelimit-remaining", "x-ratelimit-reset",
                "x-poll-interval", "x-github-sso", "x-github-request-id", "link",
                "content-range", "content-length", "content-type", "accept-ranges", "content-encoding",
                "last-modified",
            ] {
                if let value = response.value(forHTTPHeaderField: key), value.utf8.count <= 8192 {
                    headers[key] = value
                }
            }
            return CloudResponse(status: response.statusCode, headers: headers, data: data)
        }
    }

    private var pending = [Int: Transfer]()
    private let lock = NSLock()

    func run(_ task: URLSessionDataTask, sink: CloudSink) async throws -> CloudResponse {
        let result: Completed = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(task, sink: sink, continuation: continuation)
            }
        } onCancel: {
            self.cancel(task)
        }
        try await AcceleratedDownload.flow?.drain()
        try Task.checkCancellation()
        try result.writer?.finish()
        return result.response
    }

    private func start(
        _ task: URLSessionDataTask, sink: CloudSink, continuation: CheckedContinuation<Completed, Error>
    ) {
        let transfer = Transfer(sink, continuation)
        lock.withLock { pending[task.taskIdentifier] = transfer }
        if Task.isCancelled || transfer.flow?.attach(task) == false { cancel(task) } else { task.resume() }
    }

    func cancel(_ task: URLSessionTask) {
        complete(task, error: CancellationError())
        task.cancel()
    }

    private func complete(_ task: URLSessionTask, error: Error? = nil, redirect: CloudResponse? = nil) {
        guard let transfer = lock.withLock({ pending.removeValue(forKey: task.taskIdentifier) }) else { return }
        // A rejected credential may retry the same logical request with
        // the same flow. A 401 has not yet begun consuming object bytes.
        if transfer.startedFlow { transfer.flow?.end(failed: error != nil) }
        if let redirect {
            transfer.continuation.resume(returning: Completed(response: redirect, writer: nil))
        } else if let error {
            transfer.object = nil
            transfer.continuation.resume(throwing: error)
        } else {
            let result = Result { try Completed(response: transfer.finish(), writer: transfer.object) }
            transfer.object = nil
            transfer.continuation.resume(with: result)
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Do not hand bearer credentials or signed action headers to a new URL.
        // The release channel needs to inspect GitHub's public Location.
        // Never follow it automatically or retain any provider credentials.
        if inspectUpdateRedirects, let original = task.originalRequest,
            original.url?.scheme == "https", original.url?.host == "github.com",
            original.url?.path.hasPrefix("/airanluo-dot/ReviewPlan/releases/") == true,
            original.httpMethod == "GET", original.value(forHTTPHeaderField: "Authorization") == nil,
            original.value(forHTTPHeaderField: "Cookie") == nil,
            let next = response.value(forHTTPHeaderField: "Location"), next.utf8.count <= 8192
        {
            complete(task, redirect: CloudResponse(status: response.statusCode, headers: ["location": next]))
            completionHandler(nil)
            return
        }
        completionHandler(nil)
        complete(task, error: CloudTransportError.unsafeRoute)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            let ignoredRange = try lock.withLock {
                guard let http = response as? HTTPURLResponse,
                    http.url == dataTask.originalRequest?.url, let transfer = pending[dataTask.taskIdentifier]
                else { throw CloudTransportError.invalidResponse }
                try transfer.receive(http, head: dataTask.originalRequest?.httpMethod == "HEAD")
                if case .range = transfer.sink, http.statusCode == 200, transfer.object == nil { return true }
                return false
            }
            if ignoredRange {
                complete(dataTask)
                completionHandler(.cancel)
            } else {
                completionHandler(.allow)
            }
        } catch {
            complete(dataTask, error: error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            let hasEnough = try lock.withLock {
                guard let transfer = pending[dataTask.taskIdentifier] else { return false }
                try transfer.receive(data, task: dataTask)
                guard let status = transfer.response?.statusCode, !(200..<300).contains(status) else {
                    return false
                }
                return transfer.data.count == transfer.limit
            }
            // A failed provider request must not turn into an unbounded
            // unmetered error-body download. Keep only the redaction window.
            if hasEnough {
                complete(dataTask)
                dataTask.cancel()
            }
        } catch {
            complete(dataTask, error: error)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { complete(task); return }
        switch (error as? URLError)?.code {
        case .cancelled: complete(task, error: CancellationError())
        case .notConnectedToInternet: complete(task, error: CloudTransportError.offline)
        default: complete(task, error: CloudTransportError.network)
        }
    }
}

/// Never overwrite an existing object. The caller supplies a managed, fresh
/// staging destination, and performs its own journaled install into the library.
final class CloudObjectWriter {
    private let destination: URL
    private let scratch: URL
    private let file: FileHandle
    private let parent: Stamp
    private let inode: UInt64
    private let device: UInt64
    private var remaining: Int64
    private let allowShorter: Bool
    private var digest: GitBlobHash.DigestState
    private let oid: String?

    init(destination: URL, size: Int64, oid: String?, git: Bool, allowShorter: Bool = false) throws {
        guard !allowShorter || (oid == nil && !git) else { throw CloudTransportError.invalidObject }
        self.allowShorter = allowShorter
        let directory = destination.deletingLastPathComponent()
        guard destination.isFileURL, (destination.host ?? "").isEmpty,
            destination.query == nil, destination.fragment == nil, size >= 0,
            let stamp = try? Stamp.inspect(directory, allowingDirectory: true), stamp.isDirectory,
            !FileManager.default.fileExists(atPath: destination.path)
        else { throw CloudTransportError.disk }
        if let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
            Int64(free) < (allowShorter ? min(size, 64 << 20) : size)
        {
            throw CloudTransportError.disk
        }
        self.destination = destination
        parent = stamp
        scratch = directory.appendingPathComponent(".review-object-\(UUID().uuidString).part")
        remaining = size
        self.oid = oid
        digest = GitBlobHash.DigestState(git: git)
        if git { digest.append(Data("blob \(size)\0".utf8)) }
        file = try Self.create(scratch)
        var info = stat()
        guard flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0, fstat(file.fileDescriptor, &info) == 0,
            info.st_nlink == 1
        else { throw CloudTransportError.disk }
        inode = UInt64(info.st_ino)
        device = UInt64(truncatingIfNeeded: info.st_dev)
    }

    private var stillOwnsScratch: Bool {
        guard let folder = try? Stamp.inspect(scratch.deletingLastPathComponent(), allowingDirectory: true),
            folder.isDirectory, folder.device == parent.device, folder.inode == parent.inode,
            let current = try? Stamp.inspect(scratch)
        else { return false }
        return current.inode == inode && current.device == device
    }

    static func create(_ url: URL) throws -> FileHandle {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_WRONLY | O_EXCL | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600) } ?? -1
        }
        guard descriptor >= 0 else { throw CloudTransportError.disk }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    deinit {
        if stillOwnsScratch { _ = unlink(scratch.path) }
        try? file.close()
    }

    func append(_ bytes: Data) throws {
        guard bytes.count <= remaining else { throw CloudTransportError.invalidObject }
        do { try file.write(contentsOf: bytes) } catch { throw CloudTransportError.disk }
        remaining -= Int64(bytes.count)
        digest.append(bytes)
    }

    func finish() throws {
        let received = digest.finish()
        guard (allowShorter || remaining == 0), oid == nil || received == oid else {
            throw CloudTransportError.invalidObject
        }
        do {
            try file.synchronize()
            var info = stat()
            guard stillOwnsScratch, fstat(file.fileDescriptor, &info) == 0, info.st_nlink == 1 else {
                throw CloudTransportError.disk
            }
            // The streaming digest covers the response. Check the actual file
            // too, so an in-place mutation cannot be published under its inode.
            guard try (digest.git ? GitBlobHash.oid(file: scratch) : GitBlobHash.sha256(file: scratch)) == received,
                stillOwnsScratch, fstat(file.fileDescriptor, &info) == 0, info.st_nlink == 1
            else { throw CloudTransportError.disk }
            // Rename while holding the writer lease. No replacement, including in a race with another downloader.
            #if canImport(Darwin)
            guard renamex_np(scratch.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw CloudTransportError.disk
            }
            #else
            try FileManager.default.linkItem(at: scratch, to: destination)
            // Complete the exclusive move before returning. Waiting for deinit
            // leaves the verified output with two links while the caller uses it.
            guard stillOwnsScratch, unlink(scratch.path) == 0 else { throw CloudTransportError.disk }
            #endif
        } catch { throw CloudTransportError.disk }
    }
}

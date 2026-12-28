#if os(macOS)
import Foundation
import Network

/// One response per connection: no automatic redirects, unsolicited cookies,
/// credential lookup, decompression, unbounded header allocation or pipelining.
private struct PublicHTTPStream {
    let channel: any PublicByteChannel
    var pending = Data()
    static let crlf = Data([13, 10])
    static let maximum: Int64 = 5 << 30

    mutating func line(limit: Int) async throws -> String {
        while true {
            try Task.checkCancellation()
            if let separator = pending.range(of: Self.crlf) {
                let raw = pending[..<separator.lowerBound]
                guard raw.count <= limit, raw.allSatisfy({ $0 == 9 || $0 >= 32 && $0 != 127 }),
                    let text = String(data: raw, encoding: .isoLatin1)
                else { throw DownloadJobError.invalidResponse }
                pending.removeSubrange(pending.startIndex..<separator.upperBound)
                return text
            }
            guard pending.count <= limit, let more = try await channel.receive(), !more.isEmpty else {
                throw DownloadJobError.invalidResponse
            }
            pending.append(more)
        }
    }

    mutating func head() async throws -> CloudResponse {
        let statusLine = try await line(limit: 1024).split(separator: " ", maxSplits: 2)
        guard statusLine.count >= 2, ["HTTP/1.1", "HTTP/1.0"].contains(statusLine[0]),
            statusLine[1].count == 3, let status = Int(statusLine[1]), (100...599).contains(status)
        else { throw DownloadJobError.invalidResponse }
        var remaining = 64 << 10
        var headers = [String: String]()
        let retained: Set<String> = [
            "content-length", "transfer-encoding", "content-range", "content-encoding", "etag",
            "retry-after", "content-type", "content-disposition", "accept-ranges",
        ]
        for _ in 0..<160 {
            let raw = try await line(limit: min(remaining, 16_384))
            if raw.isEmpty {
                guard headers["transfer-encoding"] == nil || headers["content-length"] == nil else {
                    throw DownloadJobError.invalidResponse
                }
                return CloudResponse(status: status, headers: headers)
            }
            remaining -= raw.utf8.count + 2
            guard remaining > 0, let colon = raw.firstIndex(of: ":"), colon != raw.startIndex else {
                throw DownloadJobError.invalidResponse
            }
            let key = raw[..<colon].lowercased()
            guard key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
            else { throw DownloadJobError.invalidResponse }
            if retained.contains(key) {
                guard headers[key] == nil else { throw DownloadJobError.invalidResponse }
                headers[key] = String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        throw DownloadJobError.invalidResponse
    }

    mutating func take(_ amount: Int64, _ consume: (Data) async throws -> Void) async throws {
        var remaining = amount
        while remaining > 0 {
            try Task.checkCancellation()
            if pending.isEmpty {
                guard let more = try await channel.receive(), !more.isEmpty else {
                    throw CloudTransportError.network
                }
                pending = more
            }
            let count = min(Int(remaining), pending.count)
            try await consume(pending.prefix(count))
            pending.removeFirst(count)
            remaining -= Int64(count)
        }
    }

    static func declared(_ headers: [String: String]) throws -> Int64? {
        guard headers["content-encoding"]?.lowercased() ?? "identity" == "identity",
            headers["transfer-encoding"]?.lowercased() ?? "chunked" == "chunked"
        else { throw DownloadJobError.invalidResponse }
        if let raw = headers["content-length"] {
            guard raw.utf8.allSatisfy({ (48...57).contains($0) }), let count = Int64(raw), count >= 0 else {
                throw DownloadJobError.invalidResponse
            }
            guard count <= maximum else { throw DownloadJobError.tooLarge }
            return count
        }
        return nil
    }

    mutating func body(
        _ response: CloudResponse, expected: Int64?, consume: (Data) async throws -> Void
    ) async throws -> Int64 {
        let limit = expected ?? Self.maximum
        var total: Int64 = 0
        if let count = try Self.declared(response.headers) {
            guard expected == nil || expected == count else { throw DownloadJobError.invalidResponse }
            try await take(count, consume)
            total = count
        } else if response.headers["transfer-encoding"] != nil {
            while true {
                let size = try await line(limit: 1_024).prefix { $0 != ";" }
                guard (1...16).contains(size.utf8.count), size.allSatisfy(\.isHexDigit),
                    let count = Int64(size, radix: 16), count >= 0
                else { throw DownloadJobError.invalidResponse }
                if count == 0 {
                    // Consume trailers without applying their fields.
                    var allowance = 16_384
                    while true {
                        let trailer = try await line(limit: allowance)
                        if trailer.isEmpty { break }
                        allowance -= trailer.utf8.count + 2
                        guard allowance > 0 else { throw DownloadJobError.invalidResponse }
                    }
                    break
                }
                guard count <= limit - total else { throw DownloadJobError.tooLarge }
                try await take(count, consume)
                total += count
                guard try await line(limit: 1).isEmpty else { throw DownloadJobError.invalidResponse }
            }
        } else {
            while true {
                try Task.checkCancellation()
                if pending.isEmpty {
                    guard let next = try await channel.receive(), !next.isEmpty else { break }
                    pending = next
                }
                guard pending.count <= limit - total else { throw DownloadJobError.tooLarge }
                total += Int64(pending.count)
                try await consume(pending)
                pending = Data()
            }
        }
        guard pending.isEmpty, total > 0, expected == nil || expected == total else {
            throw DownloadJobError.invalidResponse
        }
        return total
    }
}

private actor PinnedPublicEndpoints {
    let targets: [NWEndpoint.Host]
    var next = 0
    init(_ targets: [NWEndpoint.Host]) { self.targets = targets }
    func pick() -> NWEndpoint.Host {
        defer { next = (next + 1) % targets.count }
        return targets[next]
    }
}

struct PublicHTTPDownload: Sendable {
    typealias Factory = @Sendable () async throws -> any PublicByteChannel
    let link: PublicDownloadLink
    let connect: Factory

    init(link: PublicDownloadLink) async throws {
        let endpoints = PinnedPublicEndpoints(try await link.resolve())
        self.link = link
        connect = { try await PublicTLSChannel(host: link.host, endpoint: endpoints.pick()) }
    }

    /// Internal wire injection for deterministic, non-network test fixtures.
    init(link: PublicDownloadLink, connect: @escaping Factory) {
        self.link = link
        self.connect = connect
    }

    /// A valid 200 from the initial probe is consumed immediately, including
    /// a chunked response with no declared total. Never ask for it twice.
    func transfer(to output: URL, observation: DownloadObservation) async throws -> CloudResponse {
        var request = URLRequest(url: link.url)
        request.httpMethod = "GET"
        let original = request
        let first = try await AcceleratedDownload.retry(observation: observation, initialDelay: 0.2) {
            try await AcceleratedDownload.connection(observation: observation) {
                await observation.stage(.probing)
                var read = original
                read.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                return try await receive(read, output: output, observation: observation, purpose: .probe)
            }
        }
        if first.status == 200 { return first }
        if first.status == 206, let range = HTTPContentRange(first.headers["content-range"]),
            let tag = HTTPResumeMetadata.strongETag(first.headers["etag"])
        {
            var operation = ObjectDownload(
                request: original, output: output, length: range.length, oid: link.identity, git: false,
                observation: observation
            ) { request, sink in
                switch sink {
                case .range(_, let start, let end, let size):
                    return try await receive(
                        request, output: output, observation: observation,
                        purpose: .range(start: start, end: end, size: size))
                case .object(_, let size, _, _):
                    return try await receive(
                        request, output: output, observation: observation, purpose: .whole(size))
                case .bytes: throw DownloadJobError.invalidResponse
                }
            }
            operation.publicProbe = tag
            return try await operation.run()
        }
        guard first.status == 206 || first.status == 416 else { throw CloudTransportError.http(first.status) }
        return try await AcceleratedDownload.retry(observation: observation, initialDelay: 0.2) {
            try await AcceleratedDownload.connection(observation: observation) {
                try await receive(original, output: output, observation: observation, purpose: .whole(nil))
            }
        }
    }

    private enum Purpose { case probe, range(start: Int64, end: Int64, size: Int64), whole(Int64?) }

    private func receive(
        _ request: URLRequest, output: URL, observation: DownloadObservation, purpose: Purpose
    ) async throws -> CloudResponse {
        guard request.httpMethod == "GET", request.url == link.url else { throw DownloadJobError.unsafeURL }
        let connection = try await connect()
        defer { connection.close() }
        let flow = AcceleratedDownload.flow
        if let flow, !flow.attachDirect({ connection.close() }) { throw CancellationError() }
        defer { flow?.end(failed: false) }
        let outbound = try link.request(
            range: request.value(forHTTPHeaderField: "Range"),
            validator: request.value(forHTTPHeaderField: "If-Range"))
        try await connection.send(outbound)
        var stream = PublicHTTPStream(channel: connection)
        let head = try await stream.head()
        if (300...399).contains(head.status) { throw DownloadJobError.redirect }
        if [401, 403, 407].contains(head.status) { throw DownloadJobError.unsuitable }
        guard head.status == 200 || head.status == 206 else { return head }
        let declared = try PublicHTTPStream.declared(head.headers)
        if head.headers["content-type"]?.lowercased().hasPrefix("text/html") == true,
            head.headers["content-disposition"]?.lowercased().hasPrefix("attachment") != true
        {
            throw DownloadJobError.unsuitable
        }
        switch purpose {
        case .probe where head.status == 206:
            guard let range = HTTPContentRange(head.headers["content-range"]), range.from == 0, range.to == 0 else {
                throw DownloadJobError.invalidResponse
            }
            guard range.length <= PublicHTTPStream.maximum else { throw DownloadJobError.tooLarge }
            _ = try await stream.body(head, expected: 1) { data in
                try await DownloadBudget.shared.bandwidth.consume(data.count)
            }
        case .range(let start, let end, let size):
            if head.status == 200 { return head }
            guard let flow, flow.isSlice,
                let response = HTTPURLResponse(
                    url: link.url, statusCode: head.status, httpVersion: "HTTP/1.1", headerFields: head.headers),
                let range = HTTPContentRange(head.headers["content-range"]),
                range.from == start, range.to == end, range.length == size
            else { throw RangeRejected() }
            try flow.begin(response)
            _ = try await stream.body(head, expected: end - start + 1) { bytes in
                try await flow.consumeDirect(bytes)
            }
        default:
            guard head.status == 200, head.headers["content-range"] == nil else {
                throw DownloadJobError.invalidResponse
            }
            var expected = declared
            if case .whole(let known) = purpose, let known { expected = known }
            let writer: any DownloadStreamWriter
            if let expected, expected > 0, let tag = HTTPResumeMetadata.strongETag(head.headers["etag"]) {
                writer = try DownloadSequentialPrefix(
                    output: output, size: expected, oid: link.identity, git: false, tag: tag,
                    locked: flow?.ownsStagingLease == true, publicSource: link.url.absoluteString)
            } else {
                writer = try CloudObjectWriter(
                    destination: output, size: expected ?? PublicHTTPStream.maximum, oid: nil, git: false,
                    allowShorter: expected == nil)
            }
            var received: Int64 = 0
            await observation.begin(bytes: 0, total: expected)
            let amount = try await stream.body(head, expected: expected) { bytes in
                if let flow {
                    try await flow.consumeDirect(bytes)
                } else {
                    try await DownloadBudget.shared.bandwidth.consume(bytes.count)
                }
                try writer.append(bytes)
                received += Int64(bytes.count)
                await observation.bytes(received, total: expected)
            }
            try Task.checkCancellation()
            try writer.finish()
            await observation.bytes(amount, total: amount)
        }
        return head
    }
}
#endif

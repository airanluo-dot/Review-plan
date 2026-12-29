#if os(macOS)
import Darwin
import Foundation
import Network
import Security
import StudyCore

/// A user-entered direct HTTPS address. It is deliberately not Codable.
/// Nothing in the Git, Markdown or Git LFS readers can construct a job.
public struct PublicDownloadLink: Sendable {
    let url: URL
    let host: String
    let originForm: String
    let identity: String
    public let suggestedName: String

    public init(_ input: String) throws {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Foundation otherwise re-escapes an existing %20 when a neighbouring
        // Unicode path component also needs encoding.
        let uri = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
        guard (1...16_384).contains(raw.utf16.count), !raw.contains("\\"),
            raw.rangeOfCharacter(from: .controlCharacters) == nil,
            let encoded = raw.addingPercentEncoding(withAllowedCharacters: uri),
            let url = URL(string: encoded, encodingInvalidCharacters: false),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == "https", components.user == nil, components.password == nil,
            components.fragment == nil, components.port == nil || components.port == 443,
            let host = url.host?.lowercased(), host.utf8.count <= 253, host.contains("."),
            host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ part in
                (1...63).contains(part.utf8.count) && part.first != "-" && part.last != "-"
                    && part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }),
            !["localhost", "local", "home", "lan", "internal", "invalid", "test", "onion", "arpa"].contains(
                host.split(separator: ".").last.map(String.init) ?? ""),
            !host.hasSuffix(".localhost"), !host.hasSuffix(".localdomain"),
            let name = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).last,
            let filename = String(name).removingPercentEncoding
        else { throw DownloadJobError.unsafeURL }
        if let ip = IPv4Address(host) {
            guard Self.publicIPv4(ip.rawValue) else { throw DownloadJobError.address }
        } else {
            guard host.split(separator: ".").last?.contains(where: \.isLetter) == true else {
                throw DownloadJobError.address
            }
        }
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        guard path.first == "/", !path.hasPrefix("//"),
            path.split(separator: "/").allSatisfy({ part in
                guard let value = String(part).removingPercentEncoding else { return false }
                return value != "." && value != ".." && !value.contains("/") && !value.contains("\\")
                    && value.rangeOfCharacter(from: .controlCharacters) == nil
            })
        else { throw DownloadJobError.unsafeURL }
        let target = path + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
        guard target.utf8.count <= 16_384, target.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else {
            throw DownloadJobError.unsafeURL
        }
        self.url = url
        self.host = host
        originForm = target
        // A renewed query is permitted only for the same public site and
        // path. A resumed representation still needs an identical strong ETag.
        let transient: Set<String> = [
            "lease", "token", "expires", "signature", "key-pair-id", "policy",
            "x-amz-signature", "x-amz-credential", "x-amz-date", "x-amz-expires",
            "x-amz-security-token", "x-goog-signature", "x-goog-credential", "x-goog-date",
        ]
        let stableQuery = (components.percentEncodedQuery ?? "").split(separator: "&").filter { field in
            let name = String(field.prefix { $0 != "=" }).removingPercentEncoding?.lowercased() ?? ""
            return !transient.contains(name)
        }.joined(separator: "&")
        identity = Digest.of(Data(("https://" + host + path + "?" + stableQuery).utf8))
        let opaque =
            filename.contains("=") || filename.range(of: "[A-Za-z0-9_-]{32,}", options: .regularExpression) != nil
        suggestedName = opaque ? "下载资料.bin" : ((try? Self.filename(filename)) ?? "下载资料.bin")
    }

    public static func filename(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 230, name.utf16.count <= 180, !name.contains("/"),
            !name.contains("\u{FFFD}"), !name.hasPrefix("."), !name.hasSuffix("."),
            !name.unicodeScalars.contains(where: { scalar in
                scalar.properties.generalCategory == .format || scalar.properties.generalCategory == .control
                    || "\\:*?\"<>|".unicodeScalars.contains(scalar)
            })
        else { throw DownloadJobError.invalidName }
        let stem = name.split(separator: ".").first?.uppercased() ?? ""
        guard !["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(stem),
            stem.range(of: "^(COM|LPT)[1-9]$", options: .regularExpression) == nil
        else { throw DownloadJobError.invalidName }
        return name
    }

    static func availableName(_ original: String, number: Int) throws -> String {
        guard number > 1 else { return try filename(original) }
        let ext = (original as NSString).pathExtension
        var stem = (original as NSString).deletingPathExtension
        let suffix = " (\(number))" + (ext.isEmpty ? "" : "." + ext)
        while !stem.isEmpty,
            stem.utf8.count + suffix.utf8.count > 230
                || stem.utf16.count + suffix.utf16.count > 180
        {
            stem.removeLast()
        }
        guard !stem.isEmpty else { throw DownloadJobError.invalidName }
        return try filename(stem + suffix)
    }

    static func publicIPv4(_ data: Data) -> Bool {
        let ip = Array(data)
        guard ip.count == 4 else { return false }
        let a = ip[0], b = ip[1], c = ip[2]
        if [0, 10, 127].contains(a) || a >= 224 { return false }
        if a == 100 && (64...127).contains(b) || a == 169 && b == 254 || a == 172 && (16...31).contains(b) {
            return false
        }
        if a == 192 && (b == 168 || b == 0 && (c == 0 || c == 2) || b == 88 && c == 99) { return false }
        if a == 198 && (b == 18 || b == 19 || b == 51 && c == 100) { return false }
        if a == 203 && b == 0 && c == 113 { return false }
        return true
    }

    static func publicIPv6(_ data: Data) -> Bool {
        let ip = Array(data)
        guard ip.count == 16, ip[0] & 0xe0 == 0x20 else { return false }
        if ip[0] == 0x20, ip[1] == 1, ip[2] < 2 || ip[2] == 0x0d && ip[3] == 0xb8 { return false }
        if ip[0] == 0x20, ip[1] == 2 { return false }
        if ip[0] == 0x3f, ip[1] == 0xff, ip[2] < 16 { return false }
        return true
    }

    /// Reject mixed public/private responses. Connect only to one of the
    /// vetted numeric addresses, with the URL's original hostname for TLS.
    func resolve() async throws -> [NWEndpoint.Host] {
        try Task.checkCancellation()
        let result = try await Task.detached(priority: .utility) { [host] () throws -> [NWEndpoint.Host] in
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            hints.ai_protocol = IPPROTO_TCP
            var first: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(host, "443", &hints, &first)
            guard status == 0, first != nil else { throw CloudTransportError.network }
            defer { freeaddrinfo(first) }
            var targets = [NWEndpoint.Host]()
            var entry = first
            while let item = entry?.pointee {
                entry = item.ai_next
                guard let address = item.ai_addr else { throw DownloadJobError.address }
                let choice: NWEndpoint.Host
                if item.ai_family == AF_INET {
                    let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    let bytes = withUnsafeBytes(of: ipv4) { Data($0) }
                    guard Self.publicIPv4(bytes), let ip = IPv4Address(bytes) else {
                        throw DownloadJobError.address
                    }
                    choice = .ipv4(ip)
                } else if item.ai_family == AF_INET6 {
                    let ipv6 = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                        $0.pointee.sin6_addr
                    }
                    let bytes = withUnsafeBytes(of: ipv6) { Data($0) }
                    guard Self.publicIPv6(bytes), let ip = IPv6Address(bytes) else {
                        throw DownloadJobError.address
                    }
                    choice = .ipv6(ip)
                } else {
                    throw DownloadJobError.address
                }
                if !targets.contains(choice) { targets.append(choice) }
            }
            guard !targets.isEmpty, targets.count <= 128 else { throw DownloadJobError.address }
            return targets
        }.value
        try Task.checkCancellation()
        return result
    }

    /// Build from a closed set of fields, never from a caller's Authorization,
    /// Cookie, Referer, proxy settings or other application's request headers.
    func request(range: String?, validator: String?) throws -> Data {
        var lines = [
            "GET \(originForm) HTTP/1.1", "Host: \(host)", "User-Agent: \(ReviewPlanVersion.userAgent)",
            "Accept: */*", "Accept-Encoding: identity", "Connection: close",
        ]
        if let range {
            guard range.wholeMatch(of: #/^bytes=[0-9]+-[0-9]+$/#) != nil else {
                throw DownloadJobError.invalidResponse
            }
            lines.append("Range: " + range)
        }
        if let validator {
            guard range != nil, HTTPResumeMetadata.strongETag(validator) != nil,
                GitHubCloud.validHeader(validator)
            else { throw DownloadJobError.invalidResponse }
            lines.append("If-Range: " + validator)
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }
}

protocol PublicByteChannel: Sendable {
    func send(_ bytes: Data) async throws
    func receive() async throws -> Data?
    func close()
}

/// Network.framework pins the vetted IP instead of trusting a second name
/// lookup. Default system trust and a hostname-specific TLS policy are both
/// required. This channel has no cookie jar, credential storage or redirects.
final class PublicTLSChannel: PublicByteChannel, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "ReviewPlan.HTTPS.file")
    private let lock = NSLock()
    private var ended = false
    private var timedOut = false

    init(host: String, endpoint: NWEndpoint.Host) throws {
        switch endpoint {
        case .ipv4(let address) where PublicDownloadLink.publicIPv4(address.rawValue): break
        case .ipv6(let address) where PublicDownloadLink.publicIPv6(address.rawValue): break
        default: throw DownloadJobError.address
        }
        let options = NWProtocolTLS.Options()
        let security = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        sec_protocol_options_set_tls_server_name(security, host)
        sec_protocol_options_add_tls_application_protocol(security, "http/1.1")
        sec_protocol_options_set_verify_block(
            security,
            { _, trust, complete in
                let reference = sec_trust_copy_ref(trust).takeRetainedValue()
                let policy = SecPolicyCreateSSL(true, host as CFString)
                guard SecTrustSetPolicies(reference, policy) == errSecSuccess,
                    SecTrustSetNetworkFetchAllowed(reference, false) == errSecSuccess
                else { complete(false); return }
                complete(SecTrustEvaluateWithError(reference, nil))
            }, DispatchQueue.global(qos: .utility))
        let parameters = NWParameters(tls: options, tcp: .init())
        parameters.preferNoProxies = true
        parameters.prohibitedInterfaceTypes = [.loopback]
        connection = NWConnection(host: endpoint, port: .https, using: parameters)
        connection.start(queue: queue)
    }

    private func wait<T: Sendable>(
        _ operation: (@escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        try Task.checkCancellation()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30)
        timer.setEventHandler { [weak self] in
            self?.lock.withLock { self?.timedOut = true }
            self?.close()
        }
        timer.resume()
        defer { timer.cancel() }
        do {
            let output: T = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    operation { continuation.resume(with: $0) }
                }
            } onCancel: {
                self.close()
            }
            try Task.checkCancellation()
            return output
        } catch {
            try Task.checkCancellation()
            if lock.withLock({ timedOut }) { throw CloudTransportError.network }
            if let network = error as? NWError, case .tls = network { throw DownloadJobError.trust }
            throw CloudTransportError.network
        }
    }

    func send(_ bytes: Data) async throws {
        let _: Void = try await wait { callback in
            connection.send(
                content: bytes,
                completion: .contentProcessed { error in
                    if let error { callback(.failure(error)) } else { callback(.success(())) }
                })
        }
    }

    func receive() async throws -> Data? {
        if lock.withLock({ ended }) { return nil }
        return try await wait { callback in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 128 << 10) { data, _, complete, error in
                if let error { callback(.failure(error)); return }
                if complete { self.lock.withLock { self.ended = true } }
                callback(.success(data?.isEmpty == false ? data : nil))
            }
        }
    }

    func close() { connection.forceCancel() }
    deinit { close() }
}
#endif

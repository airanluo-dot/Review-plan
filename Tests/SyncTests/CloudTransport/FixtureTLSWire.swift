#if os(macOS)
import Darwin
import Foundation
import Security
@testable import StudyStore

/// A test-only loopback adapter. The self-contained fixture creates a new
/// authority and leaf for 127.0.0.1 on each run. Nothing is added to Keychain.
/// The app cannot configure this adapter, add a trust anchor or select a host.
private final class FixtureTLSDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let receiver = CloudReceiver()
    let authority: SecCertificate

    init(root: URL) throws {
        let bytes = try Data(contentsOf: root.appendingPathComponent("authority.der"))
        guard let authority = SecCertificateCreateWithData(nil, bytes as CFData) else {
            throw CloudTransportError.invalidResponse
        }
        self.authority = authority
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.host == "127.0.0.1",
            challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            let trust = challenge.protectionSpace.serverTrust,
            SecTrustSetAnchorCertificates(trust, [authority] as CFArray) == errSecSuccess,
            SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
            SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
            SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, "127.0.0.1" as CFString)) == errSecSuccess,
            SecTrustEvaluateWithError(trust, nil)
        else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        receiver.urlSession(
            session, task: task, willPerformHTTPRedirection: response,
            newRequest: request, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        receiver.urlSession(session, dataTask: dataTask, didReceive: response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        receiver.urlSession(session, dataTask: dataTask, didReceive: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        receiver.urlSession(session, task: task, didCompleteWithError: error)
    }
}

final class FixtureTLSWire: CloudWire {
    private let port: Int
    private let scenario: String
    private let delegate: FixtureTLSDelegate
    private let session: URLSession

    init(root: URL, port: Int, scenario: String) throws {
        self.port = port
        self.scenario = scenario
        delegate = try FixtureTLSDelegate(root: root)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 32
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        guard let origin = request.url, let host = origin.host,
            ["api.github.com", "github.com", "github-cloud.s3.amazonaws.com"].contains(host),
            let local = URL(string: "https://127.0.0.1:\(port)/" + origin.absoluteString.dropFirst(8)),
            local.host == "127.0.0.1", (1...65535).contains(port)
        else { throw CloudTransportError.unsafeRoute }
        var routed = request
        routed.url = local
        routed.setValue(scenario, forHTTPHeaderField: "X-ReviewPlan-Fixture")
        let task: URLSessionDataTask
        if let upload {
            task = session.uploadTask(with: routed, fromFile: upload)
        } else {
            task = session.dataTask(with: routed)
        }
        return try await delegate.receiver.run(task, sink: sink)
    }
}

#endif

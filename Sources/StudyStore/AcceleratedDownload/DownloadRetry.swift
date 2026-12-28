// Adapted for ReviewPlan from DropSpace 762419298d (Apache-2.0).
// Original download engine derived from NovaClip (MIT). See Docs/Sync/ThirdParty.
// Modified for scoped GitHub/LFS requests, pinned objects and native backpressure.
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct DownloadHTTPFailure: LocalizedError {
    let status: Int
    let retryAfter: TimeInterval?
    init(_ response: CloudResponse) {
        status = response.status
        if let raw = response.headers["retry-after"], let seconds = Int(raw), seconds >= 0 {
            retryAfter = TimeInterval(seconds)
        } else if let date = response.headers["retry-after"] {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            retryAfter = parser.date(from: date)?.timeIntervalSinceNow
        } else {
            retryAfter = nil
        }
    }
    init(_ response: HTTPURLResponse) {
        status = response.statusCode
        if let text = response.value(forHTTPHeaderField: "Retry-After"), let seconds = Int(text), seconds >= 0 {
            retryAfter = TimeInterval(seconds)
        } else if let text = response.value(forHTTPHeaderField: "Retry-After") {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0);
            formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
            retryAfter = formatter.date(from: text)?.timeIntervalSinceNow
        } else {
            retryAfter = nil
        }
    }
    var errorDescription: String? { "Download HTTP status \(status)" }
    var transient: Bool { status == 408 || status == 429 || (500...599).contains(status) }
}

enum DownloadRetry {
    static func run<T: Sendable>(
        initialDelay: Double = 1,
        retrying: @Sendable (Int) async -> Void = { _ in },
        backPressure: @Sendable (Int?, TimeInterval) async -> Void = { _, _ in },
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            do { return try await operation() } catch {
                try Task.checkCancellation()
                let transient: Bool
                if let http = error as? DownloadHTTPFailure {
                    transient = http.transient
                } else if let network = error as? URLError {
                    transient = [
                        .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
                        .notConnectedToInternet,
                    ].contains(network.code)
                } else {
                    transient = (error as? CloudTransportError) == .network
                }
                guard transient, attempt < 3 else { throw error }
                var delay = min(16, initialDelay * pow(2, Double(attempt - 1))) * Double.random(in: 0.9...1.1)
                if let after = (error as? DownloadHTTPFailure)?.retryAfter, after > delay {
                    guard after <= 120 else { throw error }; delay = after
                }
                await backPressure((error as? DownloadHTTPFailure)?.status, delay)
                await retrying(attempt + 1)
                try await Task.sleep(for: .seconds(delay)); attempt += 1
            }
        }
    }
}

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The legacy explicit read-only source uses the same scheduler, receiver,
/// transfer integrity and rate policy, with its own credential and GET scope.
final class GitHubTransport: Sendable {
    typealias Receiver = CloudReceiver
    private let session: CloudURLSession
    private let budget: CloudRequestBudget
    private let fixtureID: UUID?
    private var fixtureRoot: URL? {
        fixtureID.map { FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlan-HTTP-\($0)") }
    }

    init(protocolClasses: [URLProtocol.Type]? = nil) {
        session = CloudURLSession(protocolClasses: protocolClasses)
        budget = protocolClasses == nil ? .shared : CloudRequestBudget()
        fixtureID = protocolClasses == nil ? nil : UUID()
    }

    deinit {
        // URLProtocol fixtures must never touch the user's persistent cache.
        if let fixtureRoot { try? FileManager.default.removeItem(at: fixtureRoot) }
    }

    func get(_ request: URLRequest, limit: Int, blob: String? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard request.httpMethod == "GET", let url = request.url,
            url.scheme == "https", url.host == "api.github.com", url.port == nil,
            url.user == nil, url.password == nil, url.fragment == nil
        else { throw GitHubError.repository }
        let send: AcceleratedDownload.Send = { [budget, session] request, sink in
            try await budget.execute(userID: 0, lane: .read, pollKey: nil) {
                try await session.send(request, upload: nil, sink: sink)
            }
        }
        do {
            if let blob {
                let owner = DownloadOwner.current?.key ?? "unbound"
                let location = owner + "\n" + url.deletingLastPathComponent().path
                let base =
                    try fixtureRoot
                    ?? FileManager.default.url(
                        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let folder =
                    base
                    .appendingPathComponent("ReviewPlan/ReadOnly")
                    .appendingPathComponent(Digest.of(Data(location.utf8)))
                try FileTree.ensure(folder)
                let stage = folder.appendingPathComponent(UUID().uuidString)
                let result = try await AcceleratedDownload.transfer(
                    request, destination: stage, size: Int64(limit), oid: blob, git: true, readOnly: true,
                    session: fixtureID, send: send)
                try Self.check(result)
                let stamp = try Stamp.inspect(stage)
                defer {
                    if (try? Stamp.inspect(stage)) == stamp { try? FileManager.default.removeItem(at: stage) }
                }
                try Task.checkCancellation()
                // An immutable, immediately unlinked mapping. No mutable user
                // file is mapped and deallocated pages can be reclaimed.
                if limit >= 64 << 10 { return try Data(contentsOf: stage, options: .alwaysMapped) }
                return try FileTree.readFile(stage, limit: limit)
            }
            let result = try await AcceleratedDownload.metadata(request, limit: limit, send: send)
            try Self.check(result)
            try Task.checkCancellation()
            return result.data
        } catch is CancellationError { throw CancellationError() } catch let error as GitHubError {
            throw error
        } catch let error as CloudTransportError {
            switch error {
            case .unsafeRoute: throw GitHubError.redirect
            case .offline: throw GitHubError.offline
            case .rateLimited: throw GitHubError.rateLimited
            case .http(let status): throw GitHubError.http(status)
            case .capacity: throw GitHubError.tooLarge
            case .invalidObject: throw GitHubError.damaged
            case .invalidResponse: throw GitHubError.malformed
            default: throw GitHubError.network
            }
        } catch { throw GitHubError.network }
    }

    private static func check(_ result: CloudResponse) throws {
        switch result.status {
        case 200: return
        case 300..<400: throw GitHubError.redirect
        case 401, 403: throw GitHubError.unauthorized
        case 404, 409, 422: throw GitHubError.unavailable
        case 429: throw GitHubError.rateLimited
        default: throw GitHubError.http(result.status)
        }
    }
}

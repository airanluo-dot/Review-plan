#if os(macOS)
import Foundation
import StudyCore

/// The only source of executable updates. No account cookies, repository
/// tokens, untrusted manifest endpoints or signed URLs are ever persisted.
struct UpdateChannel: Sendable {
    static let origin = "https://github.com/airanluo-dot/ReviewPlan/releases/"
    static let feedName = "ReviewPlan-update.json"
    static let shared = UpdateChannel(wire: CloudURLSession(inspectUpdateRedirects: true))
    let wire: any CloudWire

    static func checkedRedirect(_ raw: String, allowTag: Bool) throws -> URL {
        guard raw.utf8.count <= 8192, !raw.contains("\\"),
            let url = URL(string: raw, encodingInvalidCharacters: false),
            url.scheme == "https", url.port == nil, url.user == nil, url.password == nil, url.fragment == nil
        else { throw SoftwareUpdateFailure.source }
        if allowTag {
            let prefix = origin + "download/"
            guard raw.hasPrefix(prefix), raw.hasSuffix("/" + feedName), url.query == nil,
                String(raw.dropFirst(prefix.count).dropLast(feedName.count + 1))
                    .range(
                        of: #"^v[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?-build[1-9][0-9]{0,8}\z"#,
                        options: .regularExpression) != nil
            else { throw SoftwareUpdateFailure.source }
        } else {
            let base = "https://release-assets.githubusercontent.com/github-production-release-asset/1512006981/"
            guard raw.hasPrefix(base), url.host == "release-assets.githubusercontent.com",
                let id = UUID(uuidString: url.lastPathComponent),
                String(raw.split(separator: "?")[0]) == base + id.uuidString.lowercased()
            else {
                throw SoftwareUpdateFailure.source
            }
        }
        return url
    }

    private func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.httpShouldHandleCookies = false
        req.setValue("ReviewPlan-SoftwareUpdate/1", forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return req
    }

    private func get(_ url: URL) async throws -> CloudResponse {
        try await AcceleratedDownload.metadata(request(url), limit: SoftwareRelease.feedLimit) { request, sink in
            try await wire.send(request, upload: nil, sink: sink)
        }
    }

    private func hop(_ url: URL, tag: Bool = false) async throws -> URL {
        let response = try await get(url)
        guard [301, 302, 303, 307, 308].contains(response.status), let raw = response.headers["location"] else {
            throw SoftwareUpdateFailure.unavailable
        }
        return try Self.checkedRedirect(raw, allowTag: tag)
    }

    func check() async throws -> Data {
        guard let latest = URL(string: Self.origin + "latest/download/" + Self.feedName) else {
            throw SoftwareUpdateFailure.source
        }
        let tagged = try await hop(latest, tag: true)
        let origin = try await hop(tagged)
        let reply = try await get(origin)
        guard reply.status == 200 else { throw SoftwareUpdateFailure.unavailable }
        let release = try SoftwareRelease.verified(reply.data)
        guard tagged.absoluteString == Self.origin + "download/\(release.tag)/" + Self.feedName else {
            throw SoftwareUpdateFailure.signature
        }
        return reply.data
    }

    func download(
        _ release: SoftwareRelease, to file: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        guard let asset = URL(string: Self.origin + "download/\(release.tag)/\(release.asset)") else {
            throw SoftwareUpdateFailure.source
        }
        for attempt in 0...1 {
            try Task.checkCancellation()
            let cdn = try await hop(asset)
            let run = UUID()
            let response = try await DownloadOwner.$current.withValue(nil) {
                try await AcceleratedDownload.execute(run: run, owner: nil, git: false) { observation in
                    let observer = Task {
                        while !Task.isCancelled {
                            if let row = await DownloadActivityCenter.shared.recent(scope: nil)
                                .first(where: { $0.id == run })
                            {
                                progress(row.metrics.received, release.length)
                            }
                            try await Task.sleep(for: .milliseconds(250))
                        }
                    }
                    defer { observer.cancel() }
                    return try await ObjectDownload(
                        request: request(cdn), output: file, length: release.length, oid: release.sha256,
                        git: false, observation: observation
                    ) { part, sink in
                        guard part.url == cdn, part.httpMethod == "GET",
                            part.value(forHTTPHeaderField: "Authorization") == nil,
                            part.value(forHTTPHeaderField: "Cookie") == nil
                        else { throw SoftwareUpdateFailure.source }
                        return try await wire.send(part, upload: nil, sink: sink)
                    }.run()
                }
            }
            if response.status == 200 {
                progress(release.length, release.length)
                return
            }
            guard attempt == 0, [401, 403, 410].contains(response.status) else {
                throw SoftwareUpdateFailure.network
            }
        }
        throw SoftwareUpdateFailure.unavailable
    }
}
#endif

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
            let candidate = String(raw.dropFirst(prefix.count).dropLast(feedName.count + 1))
            guard let version = SoftwareVersion(String(candidate.dropFirst())), version.channel == .stable,
                raw == prefix + version.tag + "/" + feedName, url.query == nil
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
        req.setValue("ReviewPlan-SoftwareUpdate/2", forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return req
    }

    private func get(_ url: URL, limit: Int = SoftwareRelease.feedLimit) async throws -> CloudResponse {
        try await AcceleratedDownload.metadata(request(url), limit: limit) { request, sink in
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

    private func signedFeed(_ tagged: URL, expected: SoftwareChannel) async throws -> (SoftwareRelease, Data) {
        let origin = try await hop(tagged)
        let reply = try await get(origin)
        guard reply.status == 200 else { throw SoftwareUpdateFailure.unavailable }
        let release = try SoftwareRelease.verified(reply.data)
        guard release.channel == expected,
            tagged.absoluteString == Self.origin + "download/\(release.tag)/" + Self.feedName
        else {
            throw SoftwareUpdateFailure.signature
        }
        return (release, reply.data)
    }

    func check(_ selection: SoftwareChannel = .stable) async throws -> Data {
        guard let latest = URL(string: Self.origin + "latest/download/" + Self.feedName) else {
            throw SoftwareUpdateFailure.source
        }
        let tagged = try await hop(latest, tag: true)
        let stable = try await signedFeed(tagged, expected: .stable)
        guard selection == .beta else { return stable.1 }
        // GitHub's public release feed includes prereleases. Treat each
        // entry as a version hint only. Never follow links from its body.
        guard let index = URL(string: "https://github.com/airanluo-dot/ReviewPlan/releases.atom") else {
            throw SoftwareUpdateFailure.source
        }
        let response = try await get(index, limit: ReleaseIndex.limit)
        guard response.status == 200 else { throw SoftwareUpdateFailure.unavailable }
        guard let version = try ReleaseIndex.latestBeta(in: response.data), version > stable.0.version else {
            return stable.1
        }
        guard let candidate = URL(string: Self.origin + "download/" + version.tag + "/" + Self.feedName) else {
            throw SoftwareUpdateFailure.source
        }
        return try await signedFeed(candidate, expected: .beta).1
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

/// No remote URL is constructed from unverified feed contents. Only a
/// canonical beta tag for this exact repository can be a candidate.
final class ReleaseIndex: NSObject, XMLParserDelegate {
    static let limit = 2 << 20
    private var path = [String]()
    private var latest: SoftwareVersion?
    private var foundFeed = false

    static func latestBeta(in data: Data) throws -> SoftwareVersion? {
        guard data.count <= limit, !data.contains(0), let text = String(data: data, encoding: .utf8),
            !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY")
        else {
            throw SoftwareUpdateFailure.manifest
        }
        let reader = ReleaseIndex()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), reader.foundFeed else { throw SoftwareUpdateFailure.manifest }
        return reader.latest
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes attrs: [String: String]
    ) {
        path.append(name)
        if path.count > 32 { parser.abortParsing(); return }
        if path == ["feed"] { foundFeed = attrs["xmlns"] == "http://www.w3.org/2005/Atom" }
        let base = UpdateChannel.origin + "tag/"
        guard path == ["feed", "entry", "link"], let href = attrs["href"], href.hasPrefix(base + "v"),
            let version = SoftwareVersion(String(href.dropFirst(base.count + 1))),
            version.channel == .beta, href == base + version.tag
        else { return }
        if latest.map({ version > $0 }) ?? true { latest = version }
    }

    func parser(
        _ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
        qualifiedName: String?
    ) {
        if !path.isEmpty { path.removeLast() }
    }
}
#endif

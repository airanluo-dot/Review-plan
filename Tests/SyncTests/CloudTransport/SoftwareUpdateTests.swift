#if os(macOS)
import CryptoKit
import Foundation
import Testing

@testable import StudyStore

private let updateCDN =
    "https://release-assets.githubusercontent.com/github-production-release-asset/1512006981/"
    + "c65288ae-d1d9-4cd5-acc4-64a6911d152a"
private let updateTag = UpdateChannel.origin + "download/v1.0-build7/" + UpdateChannel.feedName

private struct ReleaseFixture {
    let key = Curve25519.Signing.PrivateKey()
    let data = Data("Signed Mac archive fixture".utf8)
    var pin: String { key.publicKey.rawRepresentation.base64EncodedString() }

    func envelope(_ changes: [String: Any] = [:]) throws -> Data {
        var body: [String: Any] = [
            "schema": 1, "app": SoftwareRelease.bundleID, "channel": "stable", "architecture": "arm64",
            "version": "1.0", "build": 7, "minimumMacOS": 27, "tag": "v1.0-build7",
            "asset": "ReviewPlan-1.0-build7-macOS27-arm64.zip", "length": data.count,
            "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            "changes": "软件更新\n发布说明",
        ]
        body.merge(changes) { _, replacement in replacement }
        let payload = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        return try JSONEncoder().encode(
            SoftwareRelease.Envelope(payload: payload, signature: key.signature(for: payload)))
    }
}

/// The fake only supplies HTTPS responses. All request, rate, file, archive
/// and signature checks remain in the real release-channel implementation.
private actor UpdateWire: CloudWire {
    let metadata: Data
    let archive: Data
    let tag: String
    var hits = 0
    var expired = false

    init(_ metadata: Data, archive: Data = Data(), tag: String = updateTag, expired: Bool = false) {
        self.metadata = metadata
        self.archive = archive
        self.tag = tag
        self.expired = expired
    }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        hits += 1
        #expect(request.httpMethod == "GET")
        #expect(upload == nil)
        #expect(!request.httpShouldHandleCookies)
        for name in ["Cookie", "Authorization", "Referer"] {
            #expect(request.value(forHTTPHeaderField: name) == nil)
        }
        let address = try #require(request.url?.absoluteString)
        switch address {
        case UpdateChannel.origin + "latest/download/" + UpdateChannel.feedName:
            return .init(status: 302, headers: ["location": tag])
        case tag:
            return .init(status: 302, headers: ["location": updateCDN + "?feed"])
        case updateCDN + "?feed":
            return .init(status: 200, data: metadata)
        case UpdateChannel.origin + "download/v1.0-build7/ReviewPlan-1.0-build7-macOS27-arm64.zip":
            return .init(status: 302, headers: ["location": updateCDN + (expired ? "?old" : "?fresh")])
        case updateCDN + "?old":
            expired = false
            return .init(status: 403)
        case updateCDN + "?fresh":
            guard case let .object(destination, size, oid, git) = sink else {
                throw SoftwareUpdateFailure.source
            }
            #expect(!git && size == archive.count && oid.count == 64)
            try archive.write(to: destination, options: .withoutOverwriting)
            return .init(status: 200)
        default:
            throw SoftwareUpdateFailure.source
        }
    }
}

@Suite(.serialized)
struct SoftwareUpdateTests {
    @Test func authenticatesExactPayloadBeforeUsingVersionAndArchive() throws {
        let fixture = ReleaseFixture(), data = try fixture.envelope()
        let release = try SoftwareRelease.verified(data, key: fixture.pin)
        try release.requireNewer(than: 6, system: 27)
        try release.validateArchive(fixture.data)
        #expect(release.title == "ReviewPlan 1.0（构建 7）")
        #expect(release.page?.absoluteString == UpdateChannel.origin + "tag/v1.0-build7")
        #expect(throws: SoftwareUpdateFailure.notNewer) { try release.requireNewer(than: 7) }
        #expect(throws: SoftwareUpdateFailure.notNewer) { try release.requireNewer(than: 8) }
        #expect(throws: SoftwareUpdateFailure.notNewer) { try release.requireNewer(than: 0) }
        #expect(throws: SoftwareUpdateFailure.system) { try release.requireNewer(than: 6, system: 26) }
        #expect(throws: SoftwareUpdateFailure.archive) { try release.validateArchive(fixture.data.dropLast()) }
        #expect(throws: SoftwareUpdateFailure.archive) {
            try release.validateArchive(Data(repeating: 0, count: fixture.data.count))
        }
        #expect(throws: SoftwareUpdateFailure.signature) { try SoftwareRelease.verified(data) }
        let old = try JSONDecoder().decode(SoftwareRelease.Envelope.self, from: data)
        let changed = try JSONEncoder().encode(
            SoftwareRelease.Envelope(
                payload: old.payload + Data([32]), signature: old.signature))
        #expect(throws: SoftwareUpdateFailure.signature) { try SoftwareRelease.verified(changed, key: fixture.pin) }
        #expect(throws: SoftwareUpdateFailure.signature) {
            try SoftwareRelease.verified(Data(repeating: 0, count: SoftwareRelease.feedLimit + 1), key: fixture.pin)
        }
    }

    @Test func rejectsEvenSignedIncompatibleOrAmbiguousReleases() throws {
        let fixture = ReleaseFixture()
        let invalid: [[String: Any]] = [
            ["schema": 2], ["app": "AnotherApp"], ["channel": "nightly"], ["architecture": "x86_64"],
            ["version": "1.0\n"], ["build": 6], ["minimumMacOS": 26], ["tag": "main"],
            ["length": 0], ["length": SoftwareRelease.maximumBytes + 1], ["changes": "\u{202E}hidden"],
            ["asset": "../../Other.app"], ["sha256": String(repeating: "A", count: 64)],
        ]
        for change in invalid {
            let data = try fixture.envelope(change)
            #expect(throws: SoftwareUpdateFailure.manifest) { try SoftwareRelease.verified(data, key: fixture.pin) }
        }
    }

    @Test func restrictsRedirectsToTheExactRepositoryAndAssetNamespace() throws {
        #expect(try UpdateChannel.checkedRedirect(updateTag, allowTag: true).absoluteString == updateTag)
        let cdn = updateCDN + "?sp=r&sig=fixture%2Fx"
        #expect(try UpdateChannel.checkedRedirect(cdn, allowTag: false).absoluteString == cdn)
        for address in [
            cdn, updateTag + "?account=fixture", updateTag + "#link",
            updateTag.replacingOccurrences(of: "v1.0-build7", with: ".."),
            updateTag.replacingOccurrences(of: "airanluo-dot", with: "elsewhere"),
            updateTag.replacingOccurrences(of: "https:", with: "http:"),
        ] {
            #expect(throws: SoftwareUpdateFailure.source) {
                try UpdateChannel.checkedRedirect(address, allowTag: true)
            }
        }
        for address in [
            updateTag, updateCDN + "/../more", updateCDN + "#data",
            updateCDN.replacingOccurrences(of: "1512006981", with: "1512006982"),
            updateCDN.replacingOccurrences(of: ".com/", with: ".com.evil.invalid/"),
            updateCDN.replacingOccurrences(of: "https://", with: "https://user@"),
            updateCDN.replacingOccurrences(of: ".com/", with: ".com:444/"),
        ] {
            #expect(throws: SoftwareUpdateFailure.source) {
                try UpdateChannel.checkedRedirect(address, allowTag: false)
            }
        }
    }

    @Test func neverCachesAnUntrustedEnvelopeOrFollowsAnUnexpectedRedirect() async throws {
        let folder = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wire = UpdateWire(try ReleaseFixture().envelope())
        let store = SoftwareUpdateStore(directory: folder, channel: .init(wire: wire))
        await #expect(throws: SoftwareUpdateFailure.signature) { try await store.check(after: 6) }
        #expect(try await store.cached(after: 6) == nil)
        #expect(await wire.hits == 3)
        let bad = UpdateWire(Data(), tag: "https://example.invalid/untrusted")
        await #expect(throws: SoftwareUpdateFailure.source) { try await UpdateChannel(wire: bad).check() }
        #expect(await bad.hits == 1)
    }

    @Test func expiredDownloadReacquiresOnlyTheOfficialLink() async throws {
        let fixture = ReleaseFixture()
        let release = try SoftwareRelease.verified(fixture.envelope(), key: fixture.pin)
        let wire = UpdateWire(Data(), archive: fixture.data, expired: true)
        let folder = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("test.zip")
        try await UpdateChannel(wire: wire).download(release, to: url) { _, _ in }
        #expect(await wire.hits == 4)
        try release.validateArchive(Data(contentsOf: url))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_UPDATE_LOCAL_FIXTURE"] != nil))
    func signedLocalArchiveAndCache() async throws {
        let folder = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = try #require(ProcessInfo.processInfo.environment["REVIEWPLAN_UPDATE_LOCAL_FIXTURE"])
        let source = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: source.appendingPathComponent(UpdateChannel.feedName))
        let release = try SoftwareRelease.verified(data)
        let archive = try Data(contentsOf: source.appendingPathComponent(release.asset))
        try release.validateArchive(archive)
        let previous = release.build - 1
        let cache = SoftwareUpdateStore(
            directory: folder,
            channel: .init(
                wire: UpdateWire(
                    data, tag: UpdateChannel.origin + "download/" + release.tag + "/" + UpdateChannel.feedName)))
        #expect(try await cache.check(after: previous) == release)
        #expect(try await cache.cached(after: previous) == release)
        #expect(await !cache.isReady(release))
        let dest = folder.appendingPathComponent(release.asset)
        try archive.write(to: dest)
        #expect(await cache.isReady(release))
        #expect(try await cache.prepared(release, after: previous).archive == archive)
        try archive.dropLast().write(to: dest)
        #expect(await !cache.isReady(release))
        await #expect(throws: SoftwareUpdateFailure.archive) { try await cache.prepared(release, after: previous) }
        try archive.write(to: dest)
        #expect(try await cache.cached(after: release.build) == nil)
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        await #expect(throws: SoftwareUpdateFailure.notNewer) { try await cache.check(after: release.build + 1) }
        #expect(try await cache.check(after: release.build) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_VERIFY_PUBLISHED_UPDATE"] != nil))
    func latestPublishedVersionRoundTrip() async throws {
        let value = try #require(ProcessInfo.processInfo.environment["REVIEWPLAN_VERIFY_PUBLISHED_UPDATE"])
        let build = try #require(Int(value))
        let folder = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = SoftwareUpdateStore(directory: folder)
        let release = try #require(try await cache.check(after: build - 1))
        #expect(release.build == build)
        try await cache.download(release, after: build - 1) { _, _ in }
        let ready = try await cache.prepared(release, after: build - 1)
        #expect(try SoftwareRelease.verified(ready.envelope) == release)
        try release.validateArchive(ready.archive)
        #expect(try await cache.check(after: build) == nil)
        print("Verified latest feed, tag, signature, accelerated archive, staged copy and current build \(build).")
    }
}
#endif

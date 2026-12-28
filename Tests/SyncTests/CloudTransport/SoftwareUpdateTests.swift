#if os(macOS)
import CryptoKit
import Foundation
import Testing

@testable import StudyStore

private let updateCDN =
    "https://release-assets.githubusercontent.com/github-production-release-asset/1512006981/"
    + "c65288ae-d1d9-4cd5-acc4-64a6911d152a"
private let updateTag = UpdateChannel.origin + "download/v0.1.0/" + UpdateChannel.feedName

private struct ReleaseFixture {
    let key = Curve25519.Signing.PrivateKey()
    let data = Data("Signed Mac archive fixture".utf8)
    var pin: String { key.publicKey.rawRepresentation.base64EncodedString() }

    func envelope(_ changes: [String: Any] = [:]) throws -> Data {
        var body: [String: Any] = [
            "schema": 2, "app": SoftwareRelease.bundleID, "channel": "stable", "architecture": "arm64",
            "version": "0.1.0", "minimumMacOS": 27, "tag": "v0.1.0",
            "asset": "ReviewPlan-0.1.0-macOS27-arm64.zip", "length": data.count,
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
        case UpdateChannel.origin + "download/v0.1.0/ReviewPlan-0.1.0-macOS27-arm64.zip":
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
    private let oldVersion = SoftwareVersion("0.0.9")!
    private let shipping = SoftwareVersion("0.1.0")!
    private let later = SoftwareVersion("0.1.1")!
    private let laterBeta = SoftwareVersion("0.1.1-beta.2")!

    @Test func numericalVersionOrderAndChannelEligibility() throws {
        let values = [
            "0.0.0", "0.0.9", "0.1.0-beta.2", "0.1.0-beta.10", "0.1.0", "0.1.1-beta.1", "0.1.1",
            "0.9.12", "0.10.0", "1.0.0", "10.0.0",
        ]
        let versions = values.compactMap(SoftwareVersion.init)
        #expect(versions.count == values.count)
        #expect(versions.reversed().sorted().map(\.description) == values)
        for version in versions {
            #expect(SoftwareChannel.stable.accepts(version) == (version.beta == nil))
            #expect(SoftwareChannel.beta.accepts(version))
            #expect(try JSONDecoder().decode(SoftwareVersion.self, from: JSONEncoder().encode(version)) == version)
        }
        for invalid in [
            "0.1", "0.1.0.0", "0.01.0", "1.0-build7", "0.1.0-beta", "0.1.0-beta.0",
            "0.1.0-beta.02", "0.1.0-rc.1", "0.1.0+2", "v0.1.0", "0.1.0\n", "0.1.0-beta.1-beta.1", "0.1.0\u{202E}",
        ] {
            #expect(SoftwareVersion(invalid) == nil)
        }
        #expect(
            SoftwareVersion(bundleInfo: [
                "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "0.1.0",
                "ReviewPlanReleaseVersion": "0.1.1-beta.2",
            ]) == nil)
    }

    @Test func betaDiscoveryIgnoresForeignLinksAndLegacyTags() throws {
        let tags = ["v0.1.0-beta.2", "v0.1.0-beta.10", "v1.0-build7", "v8.0.1", "v0.1.0-beta.01"]
        let links = tags.map { "<entry><link href=\"\(UpdateChannel.origin)tag/\($0)\"/></entry>" }.joined()
        let xml = """
            <feed xmlns="http://www.w3.org/2005/Atom">\(links)
            <entry><link href="https://github.com/other/ReviewPlan/releases/tag/v9.0.0-beta.1"/></entry>
            <entry><content><link href="\(UpdateChannel.origin)tag/v5.0.0-beta.1"/></content></entry></feed>
            """
        let beta = try #require(try ReleaseIndex.latestBeta(in: Data(xml.utf8)))
        #expect(beta.description == "0.1.0-beta.10" && beta < shipping)
        for bad in ["<html/>", "<feed>", "<!DOCTYPE feed><feed/>"] {
            #expect(throws: SoftwareUpdateFailure.manifest) { try ReleaseIndex.latestBeta(in: Data(bad.utf8)) }
        }
        let fixture = ReleaseFixture()
        let box = try fixture.envelope([
            "version": beta.description, "tag": beta.tag,
            "channel": "beta", "asset": beta.archiveName,
        ])
        let signed = try SoftwareRelease.verified(box, key: fixture.pin)
        #expect(signed.channel == .beta)
        try signed.requireNewer(than: SoftwareVersion("0.1.0-beta.2")!)
        #expect(throws: SoftwareUpdateFailure.notNewer) { try signed.requireNewer(than: shipping) }
        let stable = try SoftwareRelease.verified(fixture.envelope(), key: fixture.pin)
        try stable.requireNewer(than: beta)
        #expect(throws: SoftwareUpdateFailure.source) {
            try UpdateChannel.checkedRedirect(
                UpdateChannel.origin + "download/" + beta.tag + "/" + UpdateChannel.feedName, allowTag: true)
        }
    }

    @Test func authenticatesExactPayloadBeforeUsingVersionAndArchive() throws {
        let fixture = ReleaseFixture(), data = try fixture.envelope()
        let release = try SoftwareRelease.verified(data, key: fixture.pin)
        try release.requireNewer(than: oldVersion, system: 27)
        try release.validateArchive(fixture.data)
        #expect(release.title == "ReviewPlan 0.1.0 · 正式版")
        #expect(release.page?.absoluteString == UpdateChannel.origin + "tag/v0.1.0")
        #expect(throws: SoftwareUpdateFailure.notNewer) { try release.requireNewer(than: shipping) }
        #expect(throws: SoftwareUpdateFailure.notNewer) { try release.requireNewer(than: later) }
        #expect(throws: SoftwareUpdateFailure.notNewer) { try release.requireNewer(than: laterBeta) }
        #expect(throws: SoftwareUpdateFailure.system) { try release.requireNewer(than: oldVersion, system: 26) }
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
            ["schema": 1], ["app": "AnotherApp"], ["channel": "nightly"], ["architecture": "x86_64"],
            ["version": "1.0\n"], ["channel": "beta"], ["minimumMacOS": 26], ["tag": "main"],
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
            updateTag.replacingOccurrences(of: "v0.1.0", with: ".."),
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
        await #expect(throws: SoftwareUpdateFailure.signature) { try await store.check(after: oldVersion) }
        #expect(try await store.cached(after: oldVersion) == nil)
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
        let previous = try #require(SoftwareVersion("0.0.0"))
        let cache = SoftwareUpdateStore(
            directory: folder,
            channel: .init(
                wire: UpdateWire(
                    data, tag: UpdateChannel.origin + "download/" + release.tag + "/" + UpdateChannel.feedName)))
        if release.channel == .beta {
            try data.write(to: folder.appendingPathComponent("signed-v2-beta.json"))
            #expect(try await cache.cached(after: previous, selection: .stable) == nil)
            #expect(try await cache.cached(after: previous, selection: .beta) == release)
            try archive.write(to: folder.appendingPathComponent(release.asset))
            #expect(await !cache.isReady(release, selection: .stable))
            #expect(await cache.isReady(release, selection: .beta))
            await #expect(throws: SoftwareUpdateFailure.signature) {
                try await cache.prepared(release, after: previous, selection: .stable)
            }
            #expect(try await cache.prepared(release, after: previous, selection: .beta).archive == archive)
            return
        }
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
        #expect(try await cache.cached(after: release.version) == nil)
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        await #expect(throws: SoftwareUpdateFailure.notNewer) {
            try await cache.check(after: SoftwareVersion("9999.9999.9999")!)
        }
        #expect(try await cache.check(after: release.version) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_VERIFY_PUBLISHED_UPDATE"] != nil))
    func latestPublishedVersionRoundTrip() async throws {
        let value = try #require(ProcessInfo.processInfo.environment["REVIEWPLAN_VERIFY_PUBLISHED_UPDATE"])
        let expected = try #require(SoftwareVersion(value))
        let installed = try #require(
            SoftwareVersion(
                ProcessInfo.processInfo.environment["REVIEWPLAN_INSTALLED_VERSION"] ?? oldVersion.description))
        let folder = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = SoftwareUpdateStore(directory: folder)
        for selection in SoftwareChannel.allCases {
            let release = try #require(try await cache.check(after: installed, selection: selection))
            #expect(selection.accepts(release.version))
            if selection == .stable {
                #expect(release.version == expected)
            } else {
                #expect(release.version >= expected)
            }
            try await cache.download(release, after: installed, selection: selection) { _, _ in }
            let ready = try await cache.prepared(release, after: installed, selection: selection)
            #expect(try SoftwareRelease.verified(ready.envelope) == release)
            try release.validateArchive(ready.archive)
            #expect(try await cache.check(after: release.version, selection: selection) == nil)
            print(
                "Verified live \(selection.rawValue) channel, signature, archive and current version \(release.version)."
            )
        }
    }
}
#endif

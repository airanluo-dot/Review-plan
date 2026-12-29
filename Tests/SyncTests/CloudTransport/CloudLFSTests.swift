import Foundation
import Testing

@testable import StudyStore

@Suite struct CloudLFSTests {
    typealias F = RPFixture
    static var pointer: LFSPointer {
        get throws { try LFSPointer(oid: Digest.of(F.item), size: Int64(F.item.count)) }
    }

    static func batch(_ pointer: LFSPointer, actions: [String: Any] = [:]) throws -> CloudResponse {
        try F.json([
            "transfer": "basic", "hash_algo": "sha256",
            "objects": [
                ["oid": pointer.oid, "size": pointer.size, "authenticated": true, "actions": actions]
            ],
        ])
    }

    @Test func canonicalPointerAndCheckedAttributesRoundTrip() throws {
        let value = try Self.pointer
        let expected = "version https://git-lfs.github.com/spec/v1\noid sha256:\(value.oid)\nsize 4\n"
        #expect(value.data == Data(expected.utf8))
        #expect(try LFSPointer(data: value.data) == value)
        for invalid in [
            expected + "\n", String(expected.dropLast()),
            expected.replacingOccurrences(of: "size 4", with: "size 04"),
            expected.replacingOccurrences(of: "size 4", with: "size -4"),
            expected.replacingOccurrences(of: "sha256:", with: "sha1:"),
            expected.replacingOccurrences(of: value.oid, with: value.oid.uppercased()),
            expected + String(repeating: "x", count: 1_024),
            expected.replacingOccurrences(of: "oid ", with: "ext-0-extra sha256:x\noid "),
        ] {
            #expect(throws: CloudTransportError.invalidPointer) { try LFSPointer(data: Data(invalid.utf8)) }
        }
        for user in ["", "*.txt text eol=lf", "*.md text\r\n# custom rule\r\n"] {
            let original = Data(user.utf8)
            let paths = ["content/课程/附件/课 1 [a]*?.jpg", "content/asset.bin"]
            let merged = try LFSAttributes.merging(original, paths: paths)
            #expect(merged.starts(with: original))
            #expect(try LFSAttributes.merging(merged, paths: paths.reversed()) == merged)
            #expect(try LFSAttributes.merging(merged, paths: []) == original)
            let changed = String(decoding: merged, as: UTF8.self).replacingOccurrences(of: "-text", with: "text")
            #expect(throws: CloudTransportError.attributesConflict) {
                try LFSAttributes.merging(Data(changed.utf8), paths: [])
            }
        }
        #expect(throws: CloudTransportError.attributesConflict) {
            try LFSAttributes.merging(nil, paths: ["content/A", "content/a"])
        }
    }

    @Test func gitHubBasicBatchThenSignedPutThenVerifyOrAlreadyPresent() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("original")
        try F.item.write(to: original)
        let pointer = try Self.pointer
        let wire = RPWire { call in
            switch call.route {
            case "POST /fixture/vault.git/info/lfs/objects/batch":
                #expect(call.url.host == "github.com")
                #expect(call.request.value(forHTTPHeaderField: "User-Agent") == ReviewPlanVersion.userAgent)
                #expect(ReviewPlanVersion.userAgent.hasPrefix("ReviewPlan/0.1.2"))
                #expect(call.auth == "Basic " + Data("x-access-token:\(F.token)".utf8).base64EncodedString())
                #expect(call.request.value(forHTTPHeaderField: "Content-Type") == GitHubCloud.lfsJSON)
                let body = try call.body()
                #expect(body["operation"] as? String == "upload")
                #expect(body["transfers"] as? [String] == ["basic"])
                #expect((body["ref"] as? [String: String])?["name"] == "refs/heads/topic/notes")
                if call.ordinal == 2 { return try Self.batch(pointer) }
                return try Self.batch(
                    pointer,
                    actions: [
                        "upload": ["href": F.server + "/upload", "header": ["Authorization": "Scoped upload"]],
                        "verify": [
                            "href": "https://github.com/fixture/vault.git/info/lfs/objects/\(pointer.oid)/verify",
                            "header": ["Authorization": "Scoped verify"],
                        ],
                    ])
            case "PUT /upload":
                #expect(call.auth == "Scoped upload")
                #expect(call.request.httpBody == nil && call.upload == original)
                #expect(try Data(contentsOf: original) == F.item)
                return CloudResponse(status: 200)
            case "POST /fixture/vault.git/info/lfs/objects/\(pointer.oid)/verify":
                #expect(call.auth == "Scoped verify")
                let body = try call.body()
                #expect(body["oid"] as? String == pointer.oid)
                #expect(body["size"] as? Int64 == pointer.size)
                return CloudResponse(status: 200)
            default: return nil
            }
        }
        let client = F.client(wire)
        for evidence in [LFSUploadEvidence.verifyCompleted, .alreadyPresent] {
            #expect(
                try await client.uploadLFS(F.repo, branch: "topic/notes", pointer: pointer, file: original)
                    == evidence)
        }
        let mutations = await wire.routes.filter { !$0.hasPrefix("GET") }
        #expect(
            mutations == [
                "POST /fixture/vault.git/info/lfs/objects/batch", "PUT /upload",
                "POST /fixture/vault.git/info/lfs/objects/\(pointer.oid)/verify",
                "POST /fixture/vault.git/info/lfs/objects/batch",
            ])
    }

    @Test func putAndVerifyFailuresNeverMarkPreparedOrModifyOriginal() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("original")
        try F.item.write(to: original)
        let pointer = try Self.pointer
        for failure in ["/put", "/verify"] {
            let wire = RPWire { call in
                if call.path.hasSuffix("/batch") {
                    return try Self.batch(
                        pointer,
                        actions: [
                            "upload": ["href": F.server + "/put"], "verify": ["href": F.server + "/verify"],
                        ])
                }
                if call.path == failure { return CloudResponse(status: 500) }
                if call.path == "/put" { return CloudResponse(status: 200) }
                return nil
            }
            await F.requiredError(.http(500)) {
                try await F.client(wire).uploadLFS(F.repo, branch: "main", pointer: pointer, file: original)
            }
            #expect(await wire.count("POST /verify") == (failure == "/put" ? 0 : 1))
            #expect(await wire.count("POST /graphql") == 0)
            #expect(try Data(contentsOf: original) == F.item)
        }
    }

    @Test func refuseUnreviewedOriginsUnexpectedHeadersAndObjectErrors() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pointer = try Self.pointer
        let target = folder.appendingPathComponent("output")
        let urls = [
            "http://github-cloud.s3.amazonaws.com/item", "https://127.0.0.1/item", "https://[::1]/item",
            "https://169.254.169.254/item", "https://user:password@github-cloud.s3.amazonaws.com/item",
            "https://github-cloud.s3.amazonaws.com:8080/item",
            "https://github-cloud.s3.amazonaws.com.example.org/item",
            "https://another-tenant.s3.amazonaws.com/item", "https://github.com/other/repo.git/info/lfs/objects/x",
            "https://github.com/fixture/vault.git/info/lfs/objects/../arbitrary", F.server + "/item#secret",
        ]
        for href in urls {
            let wire = RPWire { call in
                if call.path.hasSuffix("/batch") {
                    return try Self.batch(pointer, actions: ["download": ["href": href]])
                }
                return nil
            }
            await F.requiredError(.unsafeRoute) {
                try await F.client(wire).downloadLFS(F.repo, branch: "main", pointer: pointer, to: target)
            }
            #expect(await wire.routes.last?.hasSuffix("/batch") == true)
        }
        for key in ["Cookie", "Proxy-Authorization", "Connection", "Referer", "Range"] {
            let wire = RPWire { call in
                if call.path.hasSuffix("/batch") {
                    return try Self.batch(
                        pointer,
                        actions: [
                            "download": ["href": F.server + "/item", "header": [key: "forbidden"]]
                        ])
                }
                return nil
            }
            await F.requiredError(.unsafeRoute) {
                try await F.client(wire).downloadLFS(F.repo, branch: "main", pointer: pointer, to: target)
            }
            #expect(await wire.count("GET /item") == 0)
        }
        let cases: [(Int, String, CloudTransportError)] = [
            (404, "missing", .lfsUnavailable), (403, "LFS quota reached", .lfsQuota),
            (422, "bad size", .invalidObject),
            (403, "no permission", .forbidden),
        ]
        for (code, reason, expected) in cases {
            let wire = RPWire { call in
                if call.path.hasSuffix("/batch") {
                    return try F.json([
                        "objects": [
                            ["oid": pointer.oid, "size": pointer.size, "error": ["code": code, "message": reason]]
                        ]
                    ])
                }
                return nil
            }
            await F.requiredError(expected) {
                try await F.client(wire).downloadLFS(F.repo, branch: "main", pointer: pointer, to: target)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func expiryRefreshUsesOnlyActionHeadersAndPreservesOldFiles() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("output")
        let pointer = try Self.pointer
        let wire = RPWire { call in
            if call.path.hasSuffix("/batch") {
                let download: [String: Any] = [
                    "href": F.server + "/file?attempt=\(call.ordinal)", "expires_in": call.ordinal == 1 ? 0 : 120,
                    "expires_at": "1970-01-01T00:00:00Z",
                ]
                return try Self.batch(pointer, actions: ["download": download])
            }
            if call.path == "/file" {
                #expect(call.auth == nil)
                #expect(call.value("attempt") == String(call.ordinal + 1))
                if call.ordinal == 1 { return CloudResponse(status: 403) }
                return try call.receive(F.item)
            }
            return nil
        }
        let client = F.client(wire)
        try await client.downloadLFS(F.repo, branch: "main", pointer: pointer, to: target)
        #expect(try Data(contentsOf: target) == F.item)
        #expect(await wire.count("POST /fixture/vault.git/info/lfs/objects/batch") == 3)
        await F.requiredError(.disk) {
            try await client.downloadLFS(F.repo, branch: "main", pointer: pointer, to: target)
        }
        #expect(try Data(contentsOf: target) == F.item)
    }

    @Test func noPartialInstallOnOverrunTruncationCorruptionOrSymlink() throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("target")
        for body in [Data("xy".utf8), Data("longer".utf8), Data("abcd".utf8)] {
            #expect(throws: CloudTransportError.invalidObject) {
                let writer = try CloudObjectWriter(destination: target, size: 4, oid: Digest.of(F.item), git: false)
                try writer.append(body)
                try writer.finish()
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
        let original = folder.appendingPathComponent("original")
        try F.item.write(to: original)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: original)
        #expect(throws: CloudTransportError.invalidObject) { try GitBlobHash.sha256(file: target) }
        #expect(throws: CloudTransportError.disk) {
            try CloudObjectWriter(destination: target, size: 4, oid: Digest.of(F.item), git: false)
        }
        #expect(try Data(contentsOf: original) == F.item)
    }
}

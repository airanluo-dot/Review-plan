import Foundation
import Testing

@testable import StudyStore

@Suite struct CloudGitTests {
    typealias F = RPFixture

    @Test func fixedRefEscapingConditionalRequestsAndUnrelatedBranchMovement() async throws {
        let branch = "term/第一课&week=2"
        let target = try F.folder()
        defer { try? FileManager.default.removeItem(at: target) }
        let oid = GitBlobHash.oid(F.item)
        let wire = RPWire { call in
            switch call.path {
            case "/repos/fixture/vault/git/ref/heads/\(branch)":
                #expect(call.query.isEmpty)
                if call.ordinal == 2 {
                    #expect(call.request.value(forHTTPHeaderField: "If-None-Match") == "\"abc\"")
                    return CloudResponse(status: 304)
                }
                return try F.json(
                    F.reference(call.ordinal == 1 ? F.base : F.later, branch: branch),
                    headers: ["etag": "\"abc\""])
            case "/repos/fixture/vault/git/commits/\(F.base)":
                return try F.json(F.gitCommit(F.base, tree: F.oldTree, parents: []))
            case "/repos/fixture/vault/git/trees/\(F.oldTree)":
                return try F.json(F.tree(F.oldTree, [F.file("doc.md", oid: oid)]))
            case "/repos/fixture/vault/git/blobs/\(oid)":
                #expect(call.request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.raw+json")
                return try call.receive(F.item)
            default: return nil
            }
        }
        let client = F.client(wire)
        let pinned = try await client.head(F.repo, branch: branch, etag: nil)
        #expect(pinned?.oid == F.base)
        #expect(try await client.head(F.repo, branch: branch, etag: pinned?.etag) == nil)
        let value = try await client.commit(F.repo, oid: try #require(pinned?.oid))
        #expect(try await client.head(F.repo, branch: branch, etag: nil)?.oid == F.later)
        let files = try await client.tree(F.repo, oid: value.tree)
        let file = try #require(files.first)
        let output = target.appendingPathComponent("a")
        try await client.downloadBlob(F.repo, oid: file.oid, size: file.size, to: output)
        #expect(try Data(contentsOf: output) == F.item)
        await F.requiredError(.unsafeRoute) { try await client.head(F.repo, branch: "../main", etag: nil) }
        await F.requiredError(.invalidObject) { try await client.commit(F.repo, oid: "../../git") }
    }

    @Test func truncatedTreeRebuildsFromPinnedChildrenAndCachesOnlyCompleteRows() async throws {
        let wire = RPWire { call in
            switch call.path {
            case "/repos/fixture/vault/git/trees/\(F.oldTree)":
                if call.value("recursive") != nil {
                    return try F.json(F.tree(F.oldTree, [F.file("do-not-use")], cut: true))
                }
                #expect(call.query.isEmpty)
                return try F.json(
                    F.tree(
                        F.oldTree,
                        [
                            F.file("content", oid: F.subTree, mode: "040000"),
                            F.file("vendor", mode: "160000"), F.file("readme.txt"),
                        ]))
            case "/repos/fixture/vault/git/trees/\(F.subTree)":
                let entries = (0..<4_501).map { F.file("original-\($0).md") }
                return try F.json(F.tree(F.subTree, entries))
            default: return nil
            }
        }
        let client = F.client(wire)
        for _ in 0..<2 {
            let files = try await client.tree(F.repo, oid: F.oldTree)
            #expect(files.count == 4_503)
            #expect(files.contains { $0.path == "content/original-4500.md" })
            #expect(files.contains { $0.mode == "160000" && $0.path == "vendor" })
            #expect(!files.contains { $0.path == "do-not-use" })
        }
        #expect(await wire.count("GET /repos/fixture/vault/git/trees/\(F.subTree)") == 1)
        #expect(await wire.count("GET /repos/fixture/vault/git/blobs/\(F.other)") == 0)
    }

    @Test func incompleteAndMalformedTreesFailClosed() async throws {
        for scenario in 0...5 {
            let wire = RPWire { call in
                guard call.path.hasSuffix(F.oldTree) else { return nil }
                switch scenario {
                case 0: return try F.json(F.tree(F.oldTree, [], cut: true))
                case 1: return try F.json(F.tree(F.oldTree, [F.file("missing/a")]))
                case 2: return try F.json(F.tree(F.oldTree, [F.file("a"), F.file("a")]))
                case 3: return try F.json(F.tree(F.oldTree, [F.file("../a")]))
                case 4: return try F.json(F.tree(F.newTree, []))
                default: return try F.json(F.tree(F.oldTree, [F.file("a", size: -1)]))
                }
            }
            await F.requiredError(.incompleteTree) { try await F.client(wire).tree(F.repo, oid: F.oldTree) }
        }
        let missing = RPWire { call in
            if call.path.hasSuffix("/heads/main") { return CloudResponse(status: 404) }
            return nil
        }
        await F.requiredError(.notFound) { try await F.client(missing).head(F.repo, branch: "main", etag: nil) }
    }

    @Test func blobTreeCommitAndExactRefAreSeparateSteps() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data(repeating: 0xcf, count: (2 << 20) + 3)
        let file = folder.appendingPathComponent("object")
        try bytes.write(to: file)
        let oid = GitBlobHash.oid(bytes)
        let batch = UUID()
        let wire = RPWire { call in
            switch call.route {
            case "POST /repos/fixture/vault/git/blobs":
                let body = try call.body()
                #expect(call.upload != nil && call.request.httpBody == nil)
                #expect(body["encoding"] as? String == "base64")
                let encoded = try #require(body["content"] as? String)
                #expect(Data(base64Encoded: encoded) == bytes)
                return try F.json(["sha": oid], 201)
            case "POST /repos/fixture/vault/git/trees":
                let body = try call.body()
                #expect(body["base_tree"] as? String == F.oldTree)
                let tree = try #require(body["tree"] as? [[String: Any]])
                #expect(tree.count == 2)
                #expect(tree.first?["sha"] is NSNull)
                #expect(tree.first?["path"] as? String == "content/old.pdf")
                #expect(tree.last?["path"] as? String == "content/new.pdf")
                #expect(tree.last?["sha"] as? String == oid)
                #expect(tree.last?["mode"] as? String == "100644")
                return try F.json(["sha": F.newTree], 201)
            case "POST /repos/fixture/vault/git/commits":
                let body = try call.body()
                #expect(body["tree"] as? String == F.newTree)
                #expect(body["parents"] as? [String] == [F.base])
                #expect(body["message"] as? String == GitHubCloud.message(batch))
                return try F.json(F.gitCommit(F.commit, message: GitHubCloud.message(batch)), 201)
            case "POST /graphql":
                let input = try call.input()
                #expect(input["repositoryId"] as? String == F.repo.nodeID)
                let changes = try #require(input["refUpdates"] as? [[String: Any]])
                #expect(changes.count == 1)
                #expect(changes.first?["name"] as? String == "refs/heads/main")
                #expect(changes.first?["beforeOid"] as? String == F.base)
                #expect(changes.first?["afterOid"] as? String == F.commit)
                #expect(changes.first?["force"] as? Bool == false)
                return try F.json(["data": ["updateRefs": ["clientMutationId": batch.uuidString.lowercased()]]])
            default: return nil
            }
        }
        let client = F.client(wire)
        try await client.uploadBlob(F.repo, file: file, oid: oid, size: Int64(bytes.count))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["object"])
        let tree = try await client.createTree(
            F.repo, baseTree: F.oldTree,
            changes: [
                .init(path: "content/new.pdf", oid: oid), .init(path: "content/old.pdf", oid: nil),
            ])
        let created = try await client.createCommit(F.repo, parent: F.base, tree: tree, batchID: batch)
        #expect(await wire.count("POST /graphql") == 0)
        try await client.publish(F.repo, branch: "main", before: F.base, after: created, batchID: batch)
        #expect(await wire.count("POST /graphql") == 1)
        #expect(await wire.routes.filter { $0.hasPrefix("PATCH") }.isEmpty)
    }

    @Test func corruptUploadDuplicatePathsAndOversizeNeverReachMutation() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("object")
        try F.item.write(to: file)
        let wire = RPWire()
        let client = F.client(wire)
        await F.requiredError(.invalidObject) {
            try await client.uploadBlob(F.repo, file: file, oid: F.other, size: Int64(F.item.count))
        }
        for paths in [["content/a", "content/a"], ["../file"], [".github/workflows/w.yml"], ["/wrong"]] {
            await F.requiredError(.unsafeRoute) {
                try await client.createTree(
                    F.repo, baseTree: F.oldTree, changes: paths.map { .init(path: $0, oid: F.other) })
            }
        }
        let bytes = Data(repeating: 65, count: (512 << 10) + 1)
        try bytes.write(to: file)
        await F.requiredError(.capacity) {
            try await client.publishSmall(
                F.repo, branch: "main", before: F.base,
                changes: [
                    .init(path: "content/f.md", oid: GitBlobHash.oid(bytes), file: file)
                ], batchID: UUID())
        }
        #expect(await wire.routes.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["object"])
    }

    @Test func graphqlFailuresAndProtectedRulesNeverDowngradeToPatch() async throws {
        let scenarios: [(String, CloudTransportError)] = [
            ("empty", .publicationFailed), ("partial", .publicationFailed), ("beforeOid changed", .headMoved),
            ("GH013: Repository rule violations", .rulesRejected), ("unclassified", .publicationFailed),
        ]
        for (message, expected) in scenarios {
            let batch = UUID()
            let wire = RPWire { call in
                guard call.path == "/graphql" else { return nil }
                if message == "empty" { return try F.json(["data": [:]]) }
                let payload: [String: Any] =
                    message == "partial"
                    ? ["updateRefs": ["clientMutationId": batch.uuidString.lowercased()]] : [:]
                return try F.json(["errors": [["message": message]], "data": payload])
            }
            await F.requiredError(expected) {
                try await F.client(wire).publish(
                    F.repo, branch: "main", before: F.base, after: F.commit, batchID: batch)
            }
            #expect(await wire.routes.filter { !$0.hasPrefix("GET") } == ["POST /graphql"])
        }
    }

    @Test func fastPathUsesRefNodeAndRejectsStaleHead() async throws {
        let folder = try F.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("object")
        try F.item.write(to: file)
        let batch = UUID()
        let wire = RPWire { call in
            switch call.route {
            case "POST /graphql":
                let input = try call.input()
                #expect(input["expectedHeadOid"] as? String == F.base)
                #expect((input["branch"] as? [String: String])?["id"] == "RefNode")
                #expect((input["message"] as? [String: String])?["headline"] == GitHubCloud.message(batch))
                let files = try #require(input["fileChanges"] as? [String: [[String: String]]])
                #expect(files["deletions"] == [["path": "content/a.md"]])
                #expect(files["additions"] == [["path": "content/b.md", "contents": F.item.base64EncodedString()]])
                return try F.json([
                    "data": [
                        "createCommitOnBranch": [
                            "clientMutationId": batch.uuidString.lowercased(), "commit": ["oid": F.commit],
                        ]
                    ]
                ])
            case "GET /repos/fixture/vault/git/ref/heads/main" where call.ordinal > 1:
                return try F.json(F.reference(F.later))
            default: return nil
            }
        }
        let changes = [
            CloudChange(path: "content/b.md", oid: GitBlobHash.oid(F.item), file: file),
            CloudChange(path: "content/a.md", oid: nil),
        ]
        let client = F.client(wire)
        let oid = try await client.publishSmall(
            F.repo, branch: "main", before: F.base, changes: changes, batchID: batch)
        #expect(oid == F.commit)
        await F.requiredError(.headMoved) {
            try await client.publishSmall(F.repo, branch: "main", before: F.base, changes: changes, batchID: batch)
        }
        #expect(await wire.count("POST /graphql") == 1)
    }

    @Test func lostResponseRecoversOnlyProvenBatchAndExactTree() async throws {
        let batch = UUID()
        let message = GitHubCloud.message(batch)
        let rewind = RPWire()
        await F.requiredError(.historyUnknown) {
            try await F.client(rewind).findPublished(
                F.repo, before: F.base, head: F.base, changes: [.init(path: "doc.md", oid: F.later)], batchID: batch
            )
        }
        #expect(await rewind.routes.isEmpty)
        for scenario in ["verified", "wrongParent", "unmanagedChange", "modeChange", "truncated", "moved"] {
            let wire = RPWire { call in
                switch call.path {
                case "/repos/fixture/vault/commits":
                    #expect(call.value("sha") == F.later)
                    let latest = F.gitCommit(F.later, parents: [F.commit], listing: true)
                    if scenario == "truncated" { return try F.json([latest]) }
                    return try F.json([
                        latest,
                        F.gitCommit(
                            F.commit, parents: scenario == "wrongParent" ? [F.other] : [F.base],
                            message: scenario == "moved" ? "other device" : message, listing: true),
                    ])
                case "/repos/fixture/vault/compare/\(F.commit)...\(F.later)":
                    return try F.json([
                        "status": "ahead", "base_commit": ["sha": F.commit],
                        "merge_base_commit": ["sha": F.commit], "ahead_by": 1, "behind_by": 0,
                    ])
                case "/repos/fixture/vault/git/commits/\(F.commit)":
                    return try F.json(F.gitCommit(F.commit, message: message))
                case "/repos/fixture/vault/git/commits/\(F.base)":
                    return try F.json(F.gitCommit(F.base, tree: F.oldTree, parents: []))
                case "/repos/fixture/vault/git/trees/\(F.oldTree)":
                    return try F.json(F.tree(F.oldTree, [F.file("doc.md"), F.file("README.md")]))
                case "/repos/fixture/vault/git/trees/\(F.newTree)":
                    return try F.json(
                        F.tree(
                            F.newTree,
                            [
                                F.file("doc.md", oid: F.later),
                                F.file(
                                    "README.md", oid: scenario == "unmanagedChange" ? F.later : F.other,
                                    mode: scenario == "modeChange" ? "100755" : "100644"),
                            ]))
                default: return nil
                }
            }
            let client = F.client(wire)
            func recover() async throws -> String? {
                try await client.findPublished(
                    F.repo, before: F.base, head: F.later,
                    changes: [.init(path: "doc.md", oid: F.later)], batchID: batch)
            }
            if scenario == "verified" {
                #expect(try await recover() == F.commit)
            } else if scenario == "moved" {
                #expect(try await recover() == nil)
            } else {
                await F.requiredError(.historyUnknown) { try await recover() }
            }
            #expect(await wire.count("POST /graphql") == 0)
        }
    }
}

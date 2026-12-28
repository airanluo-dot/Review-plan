import Foundation
import StudyCore

private struct CreatedObject: Decodable { let sha: String }

extension GitHubCloud {
    static func message(_ id: UUID) -> String { "ReviewPlan sync [\(id.uuidString.lowercased())]" }

    static func validateChanges(_ changes: [CloudChange]) throws {
        guard (1...200_000).contains(changes.count) else { throw CloudTransportError.capacity }
        var seen = Set<Data>()
        for change in changes {
            try Task.checkCancellation()
            guard seen.insert(Data(change.path.utf8)).inserted,
                change.path == ".gitattributes" || (try? ContentPath.validate(change.path)) != nil
            else { throw CloudTransportError.unsafeRoute }
            if let oid = change.oid {
                try requireOID(oid)
            } else if change.file != nil {
                throw CloudTransportError.invalidObject
            }
        }
    }

    /// Serialize base64 to a temporary private file next to the immutable Git
    /// object. Do not allocate the entire expanded payload or log the body.
    static func encodeBlob(_ source: URL, oid: String, size: Int64, to target: URL) throws {
        let handle = try CloudObjectWriter.create(target)
        defer { try? handle.close() }
        var hash = GitBlobHash.DigestState(git: true)
        var remainder = Data()
        do {
            try handle.write(contentsOf: Data("{\"encoding\":\"base64\",\"content\":\"".utf8))
            try GitBlobHash.read(
                source,
                header: { count in
                    guard count == size else { throw CloudTransportError.invalidObject }
                    hash.append(Data("blob \(size)\0".utf8))
                },
                consume: { block in
                    hash.append(block)
                    // A descriptor read may return fewer bytes than requested.
                    // Hold back 0–2 bytes so padding is emitted only at EOF.
                    var bytes = block
                    if !remainder.isEmpty { bytes = remainder + block }
                    let tail = bytes.count % 3
                    remainder = Data(bytes.suffix(tail))
                    try handle.write(contentsOf: bytes.dropLast(tail).base64EncodedData())
                })
            if !remainder.isEmpty { try handle.write(contentsOf: remainder.base64EncodedData()) }
            guard hash.finish() == oid else { throw CloudTransportError.invalidObject }
            try handle.write(contentsOf: Data("\"}".utf8))
            try handle.close()
        } catch let error as CloudTransportError { throw error } catch is CancellationError {
            throw CancellationError()
        } catch { throw CloudTransportError.disk }
    }

    public func uploadBlob(_ repo: GitHubVaultRepository, file: URL, oid: String, size: Int64) async throws {
        try Self.requireOID(oid)
        guard (0...100 << 20).contains(size), file.isFileURL, (file.host ?? "").isEmpty,
            file.query == nil, file.fragment == nil
        else { throw CloudTransportError.capacity }
        let directory = file.deletingLastPathComponent()
        guard let stamp = try? Stamp.inspect(directory, allowingDirectory: true), stamp.isDirectory else {
            throw CloudTransportError.disk
        }
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).git-blob.part")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Self.encodeBlob(file, oid: oid, size: size, to: temporary)
        let current = try await checked(repo, writing: true)
        let response = try await api(
            "repos/\(current.fullName)/git/blobs", method: "POST", upload: temporary, expected: [201])
        guard try response.decode(CreatedObject.self).sha == oid else { throw CloudTransportError.invalidObject }
    }

    /// All intermediate trees are unreachable until the one final ref update.
    /// A delete comes before a possible file/directory substitution in a later page.
    public func createTree(
        _ repo: GitHubVaultRepository, baseTree: String, changes: [CloudChange]
    ) async throws -> String {
        try Self.requireOID(baseTree)
        try Self.validateChanges(changes)
        var base = baseTree
        let ordered = changes.filter { $0.oid == nil } + changes.filter { $0.oid != nil }
        var offset = 0
        while offset < ordered.count {
            var rows = [[String: Any]]()
            var estimated = 0
            while offset < ordered.count, rows.count < 4_000, estimated < 2 << 20 {
                let change = ordered[offset]
                var row: [String: Any] = ["path": change.path, "type": "blob", "mode": "100644"]
                row["sha"] = (change.oid as Any?) ?? NSNull()
                rows.append(row)
                estimated += change.path.utf8.count * 2 + 128
                offset += 1
            }
            let current = try await checked(repo, writing: true)
            let body = try Self.json(["base_tree": base, "tree": rows])
            let response = try await api(
                "repos/\(current.fullName)/git/trees", method: "POST", body: body,
                sink: .bytes(48 << 20), expected: [201])
            let sha = try response.decode(CreatedObject.self).sha
            try Self.requireOID(sha)
            base = sha
        }
        return base
    }

    public func createCommit(
        _ repo: GitHubVaultRepository, parent: String, tree: String, batchID: UUID
    ) async throws -> String {
        try Self.requireOID(parent)
        try Self.requireOID(tree)
        let current = try await checked(repo, writing: true)
        let body = try Self.json(["parents": [parent], "tree": tree, "message": Self.message(batchID)])
        let response = try await api(
            "repos/\(current.fullName)/git/commits", method: "POST", body: body, expected: [201])
        let value = try response.decode(GitCommitRecord.self).commit()
        guard value.tree == tree, value.parents == [parent], value.oid != parent,
            value.message.trimmingCharacters(in: .newlines) == Self.message(batchID)
        else { throw CloudTransportError.invalidObject }
        return value.oid
    }
}

private struct GraphResponse: Decodable {
    struct Problem: Decodable {
        let type: String?
        let message: String
    }
    struct Payload: Decodable {
        struct Commit: Decodable { let oid: String }
        let clientMutationId: String?
        let commit: Commit?
    }
    struct Payloads: Decodable {
        let updateRefs: Payload?
        let createCommitOnBranch: Payload?
    }
    let data: Payloads?
    let errors: [Problem]?
}

extension GitHubCloud {
    private func mutate(
        _ query: String, input: [String: Any], batchID: UUID, small: Bool
    ) async throws -> GraphResponse.Payload {
        let body = try Self.json(["query": query, "variables": ["input": input]])
        guard body.count <= 1 << 20 else { throw CloudTransportError.capacity }
        let response = try await api("graphql", method: "POST", body: body)
        let graph = try response.decode(GraphResponse.self)
        let result = small ? graph.data?.createCommitOnBranch : graph.data?.updateRefs
        if let errors = graph.errors, !errors.isEmpty {
            // A partial response with a payload may have moved the ref. Do not
            // mistake an error on a returned field for a failed precondition.
            guard result == nil else { throw CloudTransportError.publicationFailed }
            for problem in errors {
                let msg = problem.message.lowercased()
                let type = problem.type?.uppercased()
                if type == "RATE_LIMITED" || msg.contains("rate limit") {
                    throw await budget.pause(userID: userID, retryAfter: response.headers["retry-after"])
                }
                if msg.contains("protected branch") || msg.contains("repository rule")
                    || msg.contains("gh006") || msg.contains("gh013") || msg.contains("branch protection")
                {
                    throw CloudTransportError.rulesRejected
                }
                if type == "FORBIDDEN" { throw CloudTransportError.forbidden }
                if type == "NOT_FOUND" { throw CloudTransportError.notFound }
                if type == "STALE_DATA" || msg.contains("expectedheadoid") || msg.contains("beforeoid")
                    || msg.contains("expected head") || msg.contains("expected branch")
                    || msg.contains("is at") && (msg.contains("expected") || msg.contains("but wanted"))
                    || msg.contains("does not match the expected")
                {
                    throw CloudTransportError.headMoved
                }
            }
            throw CloudTransportError.publicationFailed
        }
        guard let result, result.clientMutationId == batchID.uuidString.lowercased() else {
            throw CloudTransportError.publicationFailed
        }
        return result
    }

    public func publish(
        _ repo: GitHubVaultRepository, branch: String, before: String, after: String, batchID: UUID
    ) async throws {
        try Self.requireOID(before)
        try Self.requireOID(after)
        guard before != after else { throw CloudTransportError.invalidObject }
        let current = try await checked(repo, branch: branch, writing: true, publishing: true)
        let query = """
            mutation ReviewPlanPublish($input: UpdateRefsInput!) {
              updateRefs(input: $input) { clientMutationId }
            }
            """
        let update: [String: Any] = [
            "name": "refs/heads/" + branch, "beforeOid": before, "afterOid": after, "force": false,
        ]
        let input: [String: Any] = [
            "clientMutationId": batchID.uuidString.lowercased(), "repositoryId": current.nodeID,
            "refUpdates": [update],
        ]
        _ = try await mutate(query, input: input, batchID: batchID, small: false)
    }

    public func publishSmall(
        _ repo: GitHubVaultRepository, branch: String, before: String, changes: [CloudChange], batchID: UUID
    ) async throws -> String {
        try Self.requireOID(before)
        guard changes.count <= 100 else { throw CloudTransportError.capacity }
        try Self.validateChanges(changes)
        var additions = [[String: String]]()
        var deletions = [[String: String]]()
        var remaining = 512 << 10
        for change in changes {
            if let oid = change.oid {
                guard let file = change.file, let stamp = try? Stamp.inspect(file) else {
                    throw CloudTransportError.invalidObject
                }
                guard stamp.size <= remaining else { throw CloudTransportError.capacity }
                let bytes = try FileTree.readFile(file, limit: remaining)
                guard GitBlobHash.oid(bytes) == oid else { throw CloudTransportError.invalidObject }
                guard String(data: bytes, encoding: .utf8) != nil, !bytes.contains(0) else {
                    throw CloudTransportError.capacity
                }
                remaining -= bytes.count
                additions.append(["path": change.path, "contents": bytes.base64EncodedString()])
            } else {
                deletions.append(["path": change.path])
            }
        }
        let current = try await checked(repo, branch: branch, writing: true, publishing: true)
        guard let ref = try await reference(current, branch: branch, etag: nil),
            let node = ref.node, Self.validHeader(node)
        else { throw CloudTransportError.invalidResponse }
        guard ref.head.oid == before else { throw CloudTransportError.headMoved }
        let query = """
            mutation ReviewPlanSmallPublish($input: CreateCommitOnBranchInput!) {
              createCommitOnBranch(input: $input) { clientMutationId commit { oid } }
            }
            """
        let input: [String: Any] = [
            "clientMutationId": batchID.uuidString.lowercased(), "branch": ["id": node],
            "expectedHeadOid": before, "message": ["headline": Self.message(batchID)],
            "fileChanges": ["additions": additions, "deletions": deletions],
        ]
        let result = try await mutate(query, input: input, batchID: batchID, small: true)
        guard let oid = result.commit?.oid, oid != before else { throw CloudTransportError.publicationFailed }
        try Self.requireOID(oid)
        return oid
    }
}

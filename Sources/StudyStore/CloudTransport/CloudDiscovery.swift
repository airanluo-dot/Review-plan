import Foundation

private struct CloudIdentity: Decodable {
    let login: String
    let id: Int64
}

private struct InstallationRecord: Decodable {
    struct Permissions: Decodable { let contents: String? }
    let id: Int64
    let account: CloudIdentity
    let permissions: Permissions
    let repository_selection: String
    let suspended_at: String?

    func installation() throws -> CloudInstallation {
        guard id > 0, account.id > 0, !account.login.isEmpty,
            ["selected", "all"].contains(repository_selection)
        else { throw CloudTransportError.invalidResponse }
        return CloudInstallation(
            id: id, account: account.login, selection: repository_selection,
            suspended: suspended_at != nil, contents: permissions.contents ?? "none")
    }
}

private struct RepositoryRecord: Decodable {
    struct Permissions: Decodable {
        let pull: Bool
        let push: Bool
    }
    enum CodingKeys: String, CodingKey {
        case id, node_id, owner, name, default_branch, visibility, archived, disabled, permissions, description,
            created_at
        case isPrivate = "private"
    }
    let id: Int64
    let node_id: String
    let owner: CloudIdentity
    let name: String
    let default_branch: String
    let visibility: String
    let isPrivate: Bool
    let archived: Bool?
    let disabled: Bool?
    let permissions: Permissions?
    let description: String?
    let created_at: String?

    var fullName: String { owner.login + "/" + name }

    func validate() throws {
        guard id > 0, owner.id > 0, GitHubCloud.validHeader(node_id),
            ["private", "public", "internal"].contains(visibility),
            (visibility == "internal" || (visibility == "private") == isPrivate),
            (try? GitHubSource(repository: fullName, ref: default_branch, path: "")) != nil
        else { throw CloudTransportError.invalidResponse }
    }

    func match(_ candidate: RepositoryRecord) throws {
        guard candidate.id == id, candidate.node_id == node_id, candidate.owner.id == owner.id,
            candidate.fullName.lowercased() == fullName.lowercased()
        else { throw CloudTransportError.identityChanged }
        guard candidate.visibility == visibility else { throw CloudTransportError.visibilityChanged }
    }

    func verifyCreation(_ request: CloudCreation, owner expected: CloudIdentity) throws {
        try validate()
        guard name.lowercased() == request.name.lowercased(), owner.id == expected.id,
            owner.login.lowercased() == expected.login.lowercased(), description == request.marker,
            let created = GitHubCloud.isoDate(created_at),
            created >= request.startedAt.addingTimeInterval(-300),
            created <= request.startedAt.addingTimeInterval(900),
            created <= Date().addingTimeInterval(300)
        else { throw CloudTransportError.creationUncertain }
        guard visibility == (request.isPrivate ? "private" : "public") else {
            throw CloudTransportError.visibilityChanged
        }
    }
}

extension GitHubCloud {
    private func user() async throws -> CloudIdentity {
        let identity = try await api("user").decode(CloudIdentity.self)
        guard identity.id == userID, (try? GitHubSource(repository: identity.login + "/check")) != nil else {
            throw CloudTransportError.identityChanged
        }
        return identity
    }

    /// Count unique numeric identities across page boundaries. An unstable
    /// total or a conflicting page is not an empty installation.
    private func pages<T>(
        _ path: String, parse: (CloudResponse) throws -> (total: Int, records: [T]), id: KeyPath<T, Int64>
    ) async throws -> [T] {
        var identities = Set<Int64>()
        var values = [T]()
        var total: Int?
        var page = 1
        while true {
            let response = try await api("\(path)?per_page=100&page=\(page)", sink: .bytes(8 << 20))
            let result = try parse(response)
            guard (0...100_000).contains(result.total), result.records.count <= 100,
                total == nil || total == result.total,
                result.records.allSatisfy({ identities.insert($0[keyPath: id]).inserted }),
                identities.count <= result.total
            else { throw CloudTransportError.invalidResponse }
            total = result.total
            values.append(contentsOf: result.records)
            if values.count == result.total { return values }
            guard !result.records.isEmpty, page < 1_000 else { throw CloudTransportError.invalidResponse }
            page += 1
        }
    }

    private func installations() async throws -> [CloudInstallation] {
        struct Page: Decodable {
            let total_count: Int
            let installations: [InstallationRecord]
        }
        let records = try await pages(
            "user/installations",
            parse: { response in
                let page = try response.decode(Page.self)
                return (page.total_count, page.installations)
            }, id: \InstallationRecord.id)
        return try records.map { try $0.installation() }
    }

    private func records(_ installation: CloudInstallation) async throws -> [RepositoryRecord] {
        guard !installation.suspended, ["read", "write"].contains(installation.contents) else { return [] }
        struct Page: Decodable {
            let total_count: Int
            let repositories: [RepositoryRecord]
        }
        let records = try await pages(
            "user/installations/\(installation.id)/repositories",
            parse: { response in
                let page = try response.decode(Page.self)
                return (page.total_count, page.repositories)
            }, id: \RepositoryRecord.id)
        return try records.filter { record in
            try record.validate()
            return record.permissions?.pull == true && record.disabled != true
        }
    }

    private func metadata(_ fullName: String) async throws -> RepositoryRecord {
        guard (try? GitHubSource(repository: fullName)) != nil else { throw CloudTransportError.unsafeRoute }
        let record = try await api("repos/" + fullName).decode(RepositoryRecord.self)
        try record.validate()
        guard record.fullName.lowercased() == fullName.lowercased() else {
            throw CloudTransportError.identityChanged
        }
        return record
    }

    /// GitHub's dedicated endpoint returns the repository's immutable hash format.
    private func repository(
        _ record: RepositoryRecord, installation: CloudInstallation, freshMetadata: Bool
    ) async throws -> GitHubVaultRepository {
        struct Algorithm: Decodable { let hash_algorithm: String }
        let detail = freshMetadata ? try await metadata(record.fullName) : record
        try record.match(detail)
        guard detail.permissions?.pull != false, detail.disabled != true else {
            throw CloudTransportError.forbidden
        }
        let algorithm: String
        if let value = await access.algorithm(for: record.id, node: record.node_id) {
            algorithm = value
        } else {
            let response = try await api("repos/\(record.fullName)/hash-algorithm")
            algorithm = try response.decode(Algorithm.self).hash_algorithm
            guard !algorithm.isEmpty, algorithm.utf8.count <= 32 else { throw CloudTransportError.invalidResponse }
            await access.remember(algorithm, for: record.id, node: record.node_id)
        }
        let writable =
            installation.contents == "write" && record.permissions?.push == true
            && detail.permissions?.push != false && detail.archived != true && algorithm == "sha1"
            && ["private", "public"].contains(detail.visibility)
        let value = GitHubVaultRepository(
            id: detail.id, nodeID: detail.node_id, installationID: installation.id, userID: userID,
            owner: detail.owner.login, name: detail.name, defaultBranch: detail.default_branch,
            visibility: detail.visibility, canWrite: writable, hashAlgorithm: algorithm)
        await access.store(value)
        return value
    }

    /// The account settings page needs installation scope, not a repository scan.
    public func authorizedInstallations() async throws -> [CloudInstallation] {
        _ = try await user()
        return try await installations()
    }

    public func discover() async throws -> CloudDiscovery {
        let installations = try await authorizedInstallations()
        var repositories = [GitHubVaultRepository]()
        var seen = Set<Int64>()
        for installation in installations {
            for record in try await records(installation) {
                guard seen.insert(record.id).inserted else { throw CloudTransportError.identityChanged }
                repositories.append(try await repository(record, installation: installation, freshMetadata: false))
            }
        }
        return CloudDiscovery(installations: installations, repositories: repositories)
    }

    /// Resolve renames only from the authorized intersection, never from a redirect.
    public func authorize(_ repo: GitHubVaultRepository) async throws -> GitHubVaultRepository {
        try Self.validate(repo)
        guard repo.userID == userID else { throw CloudTransportError.identityChanged }
        await access.remove(repo.id)
        _ = try await user()
        guard let installation = try await installations().first(where: { $0.id == repo.installationID }),
            !installation.suspended
        else { throw CloudTransportError.installationRequired }
        let rows = try await records(installation)
        guard let match = rows.first(where: { $0.id == repo.id }) else {
            if rows.contains(where: { $0.fullName.lowercased() == repo.fullName.lowercased() }) {
                throw CloudTransportError.identityChanged
            }
            throw CloudTransportError.installationRequired
        }
        guard match.node_id == repo.nodeID else { throw CloudTransportError.identityChanged }
        return try await repository(match, installation: installation, freshMetadata: true)
    }

    /// Cache the intersection for a bounded series of reads. Recheck the
    /// target before sending bytes. Re-evaluate all permissions on ref updates.
    func checked(
        _ repo: GitHubVaultRepository, branch: String? = nil, writing: Bool = false, publishing: Bool = false
    ) async throws -> GitHubVaultRepository {
        try Self.validate(repo, branch: branch)
        guard repo.userID == userID else { throw CloudTransportError.identityChanged }
        guard repo.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
        let current: GitHubVaultRepository
        let cached = await access.contains(repo)
        if publishing || !cached {
            current = try await authorize(repo)
        } else {
            current = repo
            if writing {
                let fresh = try await metadata(repo.fullName)
                guard fresh.id == repo.id, fresh.node_id == repo.nodeID else {
                    throw CloudTransportError.identityChanged
                }
                guard fresh.visibility == repo.visibility else { throw CloudTransportError.visibilityChanged }
                guard fresh.disabled != true, fresh.archived != true, fresh.permissions?.push != false else {
                    throw CloudTransportError.forbidden
                }
            }
        }
        guard current.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
        guard current.visibility == repo.visibility else { throw CloudTransportError.visibilityChanged }
        guard !writing || (current.canWrite && repo.canWrite) else { throw CloudTransportError.forbidden }
        return current
    }

    public func create(_ request: CloudCreation) async throws -> GitHubVaultRepository {
        let owner = try await user()
        guard (try? GitHubSource(repository: owner.login + "/" + request.name)) != nil else {
            throw CloudTransportError.unsafeRoute
        }
        let body = try Self.json([
            "name": request.name, "private": request.isPrivate, "auto_init": true, "hash_algorithm": "sha1",
            "description": request.marker,
        ])
        let response: CloudResponse
        do {
            response = try await api("user/repos", method: "POST", body: body, expected: [201])
        } catch CloudTransportError.http(422) {
            throw CloudTransportError.nameConflict
        } catch CloudTransportError.network {
            throw CloudTransportError.creationUncertain
        } catch CloudTransportError.http(let code) where code >= 500 {
            throw CloudTransportError.creationUncertain
        }
        let record = try response.decode(RepositoryRecord.self)
        try record.verifyCreation(request, owner: owner)
        guard let verified = try await createdRepository(request, owner: owner, expected: record) else {
            throw CloudTransportError.installationRequired
        }
        return verified
    }

    /// No POST on recovery. A repository name by itself is not a receipt.
    public func recoverCreation(_ request: CloudCreation) async throws -> GitHubVaultRepository? {
        let owner = try await user()
        guard (try? GitHubSource(repository: owner.login + "/" + request.name)) != nil else {
            throw CloudTransportError.unsafeRoute
        }
        return try await createdRepository(request, owner: owner, expected: nil)
    }

    private func createdRepository(
        _ request: CloudCreation, owner: CloudIdentity, expected: RepositoryRecord?
    ) async throws -> GitHubVaultRepository? {
        let candidates = try await installations().filter { $0.account.lowercased() == owner.login.lowercased() }
        for installation in candidates {
            let rows = try await records(installation)
            guard
                let match = rows.first(where: {
                    $0.owner.id == owner.id && $0.name.lowercased() == request.name.lowercased()
                })
            else { continue }
            try expected?.match(match)
            try match.verifyCreation(request, owner: owner)
            let repo = try await repository(match, installation: installation, freshMetadata: true)
            guard repo.hashAlgorithm == "sha1" else { throw CloudTransportError.unsupportedHash }
            guard repo.canWrite else { throw CloudTransportError.forbidden }
            // auto_init may still be pending. Never create a ref on a truly empty repository.
            do {
                guard try await head(repo, branch: repo.defaultBranch, etag: nil) != nil else {
                    throw CloudTransportError.creationUncertain
                }
            } catch CloudTransportError.notFound {
                throw CloudTransportError.creationUncertain
            } catch CloudTransportError.http(409) {
                throw CloudTransportError.creationUncertain
            }
            return repo
        }
        return nil
    }
}

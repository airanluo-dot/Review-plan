import Foundation
import StudyCore

private struct CloudIdentity: Decodable {
    let login: String
    let id: Int64
}

private struct InstallationRecord: Decodable {
    struct Permissions: Decodable {
        let contents: String?
        let administration: String?
    }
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
            suspended: suspended_at != nil, contents: permissions.contents ?? "none",
            accountID: account.id, administration: permissions.administration)
    }
}

extension CloudResponse {
    /// Only evaluated for a response to POST /user/repos. A transport error,
    /// 5xx (even with Retry-After), or a failed read after 201 is inconclusive.
    var creationRejection: CloudCreationRejection? {
        switch status {
        case 401: return .permission
        case 403:
            if headers["x-ratelimit-remaining"] == "0" || headers["retry-after"] != nil
                || message.contains("rate limit") || message.contains("abuse detection")
            { return .rateLimit }
            return .permission
        case 429: return .rateLimit
        case 400: return .validation
        case 422:
            struct Failure: Decodable {
                struct Field: Decodable { let field: String?; let code: String?; let message: String? }
                let errors: [Field]
            }
            let failures = (try? decode(Failure.self))?.errors ?? []
            let conflict = failures.contains {
                $0.field == "name" && ($0.code == "already_exists"
                    || $0.message?.lowercased().contains("already exists") == true)
            }
            return conflict ? .nameConflict : .validation
        default: return nil
        }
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

/// Decode each slot separately. An invalid name, branch or permissions
/// object must not discard the surrounding page or relax its count checks.
private struct RepositorySlot: Decodable {
    enum Key: String, CodingKey { case id, permissions, disabled, pull }
    let record: RepositoryRecord?
    let id: Int64?
    let denied: Bool

    init(from decoder: Decoder) throws {
        record = try? RepositoryRecord(from: decoder)
        let fields = try? decoder.container(keyedBy: Key.self)
        let raw = try? fields?.decode(Int64.self, forKey: .id)
        id = raw.flatMap { $0 > 0 ? $0 : nil }
        let permissions = try? fields?.nestedContainer(keyedBy: Key.self, forKey: .permissions)
        denied = (try? fields?.decode(Bool.self, forKey: .disabled)) == true
            || (try? permissions?.decode(Bool.self, forKey: .pull)) == false
    }

    func authorized(for installation: CloudInstallation) throws -> RepositoryRecord? {
        guard !denied else { return nil }
        guard let record else { throw CloudTransportError.invalidResponse }
        try record.validate()
        guard record.owner.id == installation.accountID,
            record.owner.login.lowercased() == installation.account.lowercased()
        else { throw CloudTransportError.identityChanged }
        guard record.permissions?.pull == true else { return nil }
        return record
    }
}

/// Session, identity, pagination and global cooldown failures must not be
/// turned into a successful directory with an apparently missing repository.
func isolatedDirectoryFailure(_ error: Error) throws -> String {
    try Task.checkCancellation()
    switch error {
    case let failure as CloudTransportError:
        switch failure {
        case .unauthorized, .rateLimited, .identityChanged, .visibilityChanged, .offline, .disk, .organizationPolicy:
            throw failure
        default: return failure.localizedDescription
        }
    case is SyncIssue, is ContentError: return error.localizedDescription
    default: throw error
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
        _ path: String, parse: (CloudResponse) throws -> (total: Int, records: [T]), id: (T) -> Int64?
    ) async throws -> [T] {
        var identities = Set<Int64>()
        var values = [T]()
        var total: Int?
        var page = 1
        while true {
            try Task.checkCancellation()
            let response = try await api("\(path)?per_page=100&page=\(page)", sink: .bytes(8 << 20))
            let result = try parse(response)
            guard (0...100_000).contains(result.total), result.records.count <= 100,
                total == nil || total == result.total,
                result.records.compactMap(id).allSatisfy({ identities.insert($0).inserted }),
                values.count + result.records.count <= result.total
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
            }, id: { $0.id })
        return try records.map { try $0.installation() }
    }

    private func slots(_ installation: CloudInstallation) async throws -> [RepositorySlot] {
        guard !installation.suspended, ["read", "write"].contains(installation.contents) else { return [] }
        struct Page: Decodable {
            let total_count: Int
            let repositories: [RepositorySlot]
        }
        return try await pages(
            "user/installations/\(installation.id)/repositories",
            parse: { response in
                let page = try response.decode(Page.self)
                return (page.total_count, page.repositories)
            }, id: { $0.id })
    }

    private func records(_ installation: CloudInstallation) async throws -> [RepositoryRecord] {
        try await slots(installation).compactMap { slot in
            do { return try slot.authorized(for: installation) }
            catch CloudTransportError.invalidResponse { return nil }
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
        _ record: RepositoryRecord, installation: CloudInstallation, freshMetadata: Bool,
        creation: (CloudCreation, CloudIdentity)? = nil
    ) async throws -> GitHubVaultRepository {
        struct Algorithm: Decodable { let hash_algorithm: String }
        let detail = freshMetadata ? try await metadata(record.fullName) : record
        try record.match(detail)
        if let (request, owner) = creation { try detail.verifyCreation(request, owner: owner) }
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
        var issues = [CloudRepositoryIssue]()
        var seen = Set<Int64>()
        for installation in installations {
            let rows = try await slots(installation)
            for (offset, slot) in rows.enumerated() {
                try Task.checkCancellation()
                if let id = slot.id, !seen.insert(id).inserted { throw CloudTransportError.identityChanged }
                var authorized: RepositoryRecord?
                do {
                    guard let record = try slot.authorized(for: installation) else { continue }
                    authorized = record
                    repositories.append(
                        try await repository(record, installation: installation, freshMetadata: false))
                } catch {
                    let message = try isolatedDirectoryFailure(error)
                    issues.append(.init(
                        verifiedName: authorized?.fullName, explanation: message,
                        userID: userID, installationID: installation.id, repositoryID: slot.id,
                        nodeID: authorized?.node_id, offset: offset, count: rows.count,
                        position: repositories.count + issues.count))
                }
            }
        }
        return CloudDiscovery(installations: installations, repositories: repositories, issues: issues)
    }

    public func retryRepository(_ issue: CloudRepositoryIssue) async throws -> GitHubVaultRepository {
        guard userID == issue.userID else { throw CloudTransportError.identityChanged }
        guard let installation = try await authorizedInstallations().first(where: { $0.id == issue.installationID })
        else { throw CloudTransportError.installationRequired }
        let rows = try await slots(installation)
        guard rows.count == issue.count, rows.indices.contains(issue.offset) else {
            throw CloudTransportError.invalidResponse
        }
        let slot = rows[issue.offset]
        guard issue.repositoryID == nil || slot.id == issue.repositoryID else {
            throw CloudTransportError.identityChanged
        }
        guard let record = try slot.authorized(for: installation) else {
            throw CloudTransportError.installationRequired
        }
        guard issue.nodeID == nil || issue.nodeID == record.node_id else {
            throw CloudTransportError.identityChanged
        }
        return try await repository(record, installation: installation, freshMetadata: true)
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
        try await create(request, recording: { _ in })
    }

    public func create(
        _ request: CloudCreation, recording: @escaping @Sendable (CloudCreationEvent) throws -> Void
    ) async throws -> GitHubVaultRepository {
        let owner = try await user()
        guard (try? GitHubSource(repository: owner.login + "/" + request.name)) != nil else {
            throw CloudTransportError.unsafeRoute
        }
        let personal = try await personalInstallations(owner)
        guard !personal.isEmpty else { throw CloudTransportError.installationRequired }
        guard personal.contains(where: { $0.canCreate != false }) else {
            try recording(.rejected(.permission))
            throw CloudTransportError.creationPermission
        }
        let body = try Self.json([
            "name": request.name, "private": request.isPrivate, "auto_init": true, "hash_algorithm": "sha1",
            "description": request.marker,
        ])
        let response: CloudResponse
        do {
            response = try await api(
                "user/repos", method: "POST", body: body, expected: [201, 400, 422],
                creation: recording)
        } catch CloudTransportError.forbidden {
            throw CloudTransportError.creationPermission
        } catch CloudTransportError.network {
            throw CloudTransportError.creationUncertain
        } catch CloudTransportError.http(let code) where code >= 500 {
            throw CloudTransportError.creationUncertain
        }
        if response.status != 201 {
            throw response.creationRejection == .nameConflict
                ? CloudTransportError.nameConflict : CloudTransportError.creationValidation
        }
        let record = try response.decode(RepositoryRecord.self)
        try record.verifyCreation(request, owner: owner)
        try recording(.created(id: record.id, nodeID: record.node_id))
        guard let verified = try await createdRepository(request, owner: owner, expected: record) else {
            throw CloudTransportError.installationRequired
        }
        return verified
    }

    private func personalInstallations(_ owner: CloudIdentity) async throws -> [CloudInstallation] {
        try await installations().filter {
            let matches = $0.account.lowercased() == owner.login.lowercased()
            guard matches == ($0.accountID == owner.id) else { throw CloudTransportError.identityChanged }
            return matches
        }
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
        let candidates = try await personalInstallations(owner)
        for installation in candidates {
            let rows = try await records(installation)
            guard
                let match = rows.first(where: {
                    $0.owner.id == owner.id && $0.name.lowercased() == request.name.lowercased()
                })
            else { continue }
            try expected?.match(match)
            try match.verifyCreation(request, owner: owner)
            let repo = try await repository(
                match, installation: installation, freshMetadata: true, creation: (request, owner))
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

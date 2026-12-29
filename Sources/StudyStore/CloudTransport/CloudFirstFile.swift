import Foundation

extension GitHubCloud {
    /// A missing ref is not proof of a new repository. Require an authorized,
    /// empty branch listing or the single, pinned initial default branch.
    public func hasOnlyInitialBranch(_ repo: GitHubVaultRepository, head: String?) async throws -> Bool {
        struct Branch: Decodable {
            struct Commit: Decodable { let sha: String }
            let name: String
            let commit: Commit
        }
        let current = try await checked(repo)
        let response = try await api("repos/\(current.fullName)/branches?per_page=2")
        let branches = try response.decode([Branch].self)
        guard response.headers["link"]?.contains("rel=\"next\"") != true else { return false }
        guard let head else { return branches.isEmpty }
        return branches.count == 1 && branches[0].name.utf8.elementsEqual(repo.defaultBranch.utf8)
            && branches[0].commit.sha == head
    }

    /// Git refs cannot be created in an empty repository. Contents with no
    /// sha is create-only. Never send coursework or a private record here.
    public func publishFirstManifest(
        _ repo: GitHubVaultRepository, manifest: VaultManifest
    ) async throws -> String {
        struct Receipt: Decodable {
            struct Commit: Decodable { let sha: String; let parents: [Parent] }
            struct Parent: Decodable { let sha: String }
            struct File: Decodable { let path: String; let sha: String }
            let commit: Commit
            let content: File
        }
        let current = try await checked(repo, writing: true, publishing: true)
        guard current == repo, current.defaultBranch.utf8.elementsEqual(repo.defaultBranch.utf8),
            repo.isPrivate || manifest.personalStatePolicy == "disabled",
            try await hasOnlyInitialBranch(current, head: nil)
        else { throw SyncIssue.stalePreview }
        let bytes = try manifest.encoded()
        let body = try Self.json([
            "message": "Initialize ReviewPlan vault",
            "content": bytes.base64EncodedString(),
        ])
        let response = try await api(
            "repos/\(current.fullName)/contents/\(VaultManifest.path)", method: "PUT", body: body,
            expected: [201, 409, 422])
        guard response.status == 201 else { throw SyncIssue.stalePreview }
        let receipt = try response.decode(Receipt.self)
        guard receipt.commit.parents.isEmpty, receipt.content.path == VaultManifest.path,
            receipt.content.sha == GitBlobHash.oid(bytes)
        else { throw SyncIssue.stalePreview }
        try Self.requireOID(receipt.commit.sha)
        return receipt.commit.sha
    }
}

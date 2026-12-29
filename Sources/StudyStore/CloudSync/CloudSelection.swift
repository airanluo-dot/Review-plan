import Foundation

/// The repository, its selected branch's manifest and the user's choice are
/// independent. A read-only grant affects publication, not which data can
/// be read from a private vault.
public enum CloudPersonalAccess: Sendable, Equatable {
    case checking, publicRepository, disabledByManifest, available

    public init(repository: GitHubVaultRepository, manifest: VaultManifest?) {
        guard repository.isPrivate else { self = .publicRepository; return }
        guard let manifest else { self = .checking; return }
        self = manifest.personalStatePolicy == "private-repository-only" ? .available : .disabledByManifest
    }

    public func scope(_ choice: PersonalScope) -> PersonalScope { self == .available ? choice : .none }
}

/// First-connection drafts are held by a single window, not in defaults,
/// the credentials store, or a library's durable sync binding.
public struct CloudConnectionDrafts: Sendable {
    public struct Owner: Hashable, Sendable {
        let session: String?
        let authority: String?
        let library: String

        public init(session: String?, authority: String?, library: String) {
            self.session = session
            self.authority = authority
            self.library = library
        }
    }

    private struct Target: Hashable, Sendable {
        let owner: Owner
        let user: Int64
        let installation: Int64
        let repository: Int64
        let node: String

        init(_ repo: GitHubVaultRepository, owner: Owner) {
            self.owner = owner
            user = repo.userID
            installation = repo.installationID
            repository = repo.id
            node = repo.nodeID
        }
    }

    private var last = [Owner: Target]()
    private var branches = [Target: String]()
    private var choices = [Target: [Data: SyncOptions]]()

    public init() {}

    public func selected(in directory: CloudDirectory, owner: Owner) -> CloudCandidate? {
        guard let target = last[owner] else { return nil }
        return directory.repositories.first { $0.selectable && Target($0.repository, owner: owner) == target }
    }

    public mutating func select(
        _ repository: GitHubVaultRepository, owner: Owner, branch requested: String? = nil,
        defaults: SyncOptions
    ) -> (branch: String, options: SyncOptions) {
        let target = Target(repository, owner: owner)
        let prior = branches[target]
        let branch = requested ?? prior ?? repository.defaultBranch
        // Use raw UTF-8 for Git refs, including canonically equivalent names.
        // A new branch starts from the last manual choices for this target.
        var options = choices[target]?[Data(branch.utf8)]
            ?? prior.flatMap { choices[target]?[Data($0.utf8)] } ?? defaults
        if !repository.isPrivate { options.personal = .none }
        save(options, for: repository, owner: owner, branch: branch)
        return (branch, options)
    }

    public mutating func save(
        _ options: SyncOptions, for repository: GitHubVaultRepository, owner: Owner, branch: String
    ) {
        let target = Target(repository, owner: owner)
        last[owner] = target
        branches[target] = branch
        choices[target, default: [:]][Data(branch.utf8)] = options
    }
}

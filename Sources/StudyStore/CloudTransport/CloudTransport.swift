import Foundation

/// All calls are scoped to a single GitHub.com user. The caller owns durable
/// checkpoints. Uploading an object, making a tree or making a commit never moves a ref.
public protocol CloudTransport: Sendable {
    func discover() async throws -> CloudDiscovery
    func retryRepository(_ issue: CloudRepositoryIssue) async throws -> GitHubVaultRepository
    func authorize(_ repo: GitHubVaultRepository) async throws -> GitHubVaultRepository
    func create(_ request: CloudCreation) async throws -> GitHubVaultRepository
    func create(
        _ request: CloudCreation, recording: @escaping @Sendable (CloudCreationEvent) throws -> Void
    ) async throws -> GitHubVaultRepository
    func recoverCreation(_ request: CloudCreation) async throws -> GitHubVaultRepository?
    func hasOnlyInitialBranch(_ repo: GitHubVaultRepository, head: String?) async throws -> Bool
    func publishFirstManifest(_ repo: GitHubVaultRepository, manifest: VaultManifest) async throws -> String
    func head(_ repo: GitHubVaultRepository, branch: String, etag: String?) async throws -> CloudHead?
    func commit(_ repo: GitHubVaultRepository, oid: String) async throws -> CloudCommit
    func history(_ repo: GitHubVaultRepository, branch: String, page: Int) async throws -> [CloudCommit]
    func tree(_ repo: GitHubVaultRepository, oid: String) async throws -> [CloudFile]
    func downloadBlob(_ repo: GitHubVaultRepository, oid: String, size: Int64, to: URL) async throws
    func isAncestor(_ repo: GitHubVaultRepository, ancestor: String, descendant: String) async throws -> Bool

    func uploadBlob(_ repo: GitHubVaultRepository, file: URL, oid: String, size: Int64) async throws
    func createTree(_ repo: GitHubVaultRepository, baseTree: String, changes: [CloudChange]) async throws -> String
    func createCommit(_ repo: GitHubVaultRepository, parent: String, tree: String, batchID: UUID) async throws
        -> String
    func publish(_ repo: GitHubVaultRepository, branch: String, before: String, after: String, batchID: UUID)
        async throws
    func publishSmall(
        _ repo: GitHubVaultRepository, branch: String, before: String, changes: [CloudChange], batchID: UUID
    ) async throws -> String
    func findPublished(
        _ repo: GitHubVaultRepository, before: String, head: String, changes: [CloudChange], batchID: UUID
    ) async throws -> String?

    func uploadLFS(
        _ repo: GitHubVaultRepository, branch: String, pointer: LFSPointer, file: URL
    ) async throws -> LFSUploadEvidence
    func downloadLFS(_ repo: GitHubVaultRepository, branch: String, pointer: LFSPointer, to: URL) async throws
}

public enum CloudCreationRejection: String, Sendable, Codable {
    case permission, validation, rateLimit, nameConflict
}

/// These receipts describe the repository POST itself. An authorization
/// failure while checking the new repository is never a rejection receipt.
public enum CloudCreationEvent: Sendable {
    case submitting
    case rejected(CloudCreationRejection)
    case created(id: Int64, nodeID: String)
}

extension CloudTransport {
    public func hasOnlyInitialBranch(_ repo: GitHubVaultRepository, head: String?) async throws -> Bool { false }

    public func publishFirstManifest(_ repo: GitHubVaultRepository, manifest: VaultManifest) async throws -> String {
        throw SyncIssue.notInitialized
    }

    public func retryRepository(_ issue: CloudRepositoryIssue) async throws -> GitHubVaultRepository {
        throw CloudTransportError.invalidResponse
    }

    /// Without transport-specific evidence an error after this point must
    /// always be reconciled by lookup. Test and custom transports can opt in
    /// to recording more precise submission and rejection boundaries.
    public func create(
        _ request: CloudCreation, recording: @escaping @Sendable (CloudCreationEvent) throws -> Void
    ) async throws -> GitHubVaultRepository {
        try recording(.submitting)
        return try await create(request)
    }
}

public struct GitHubVaultRepository: Codable, Hashable, Sendable, Identifiable {
    public let id: Int64
    public let nodeID: String
    public let installationID: Int64
    public let userID: Int64
    public let owner: String
    public let name: String
    public let defaultBranch: String
    public let visibility: String
    public let canWrite: Bool
    public let hashAlgorithm: String

    public var fullName: String { owner + "/" + name }
    public var isPrivate: Bool { visibility == "private" }

    public init(
        id: Int64, nodeID: String, installationID: Int64, userID: Int64, owner: String,
        name: String, defaultBranch: String, visibility: String, canWrite: Bool, hashAlgorithm: String
    ) {
        self.id = id
        self.nodeID = nodeID
        self.installationID = installationID
        self.userID = userID
        self.owner = owner
        self.name = name
        self.defaultBranch = defaultBranch
        self.visibility = visibility
        self.canWrite = canWrite
        self.hashAlgorithm = hashAlgorithm
    }
}

public struct CloudInstallation: Hashable, Sendable, Identifiable {
    public let id: Int64
    public let account: String
    public let selection: String
    public let suspended: Bool
    public let contents: String
    public let accountID: Int64?
    public let administration: String?

    public init(
        id: Int64, account: String, selection: String, suspended: Bool, contents: String,
        accountID: Int64? = nil, administration: String? = nil
    ) {
        self.id = id
        self.account = account
        self.selection = selection
        self.suspended = suspended
        self.contents = contents
        self.accountID = accountID
        self.administration = administration
    }

    /// A missing permission field is not positive evidence of a grant.
    /// Only the create endpoint can settle an indeterminate answer.
    public var canCreate: Bool? {
        guard !suspended, contents == "write" else { return false }
        return administration.map { $0 == "write" }
    }
}

public struct CloudDiscovery: Sendable {
    public let installations: [CloudInstallation]
    public let repositories: [GitHubVaultRepository]
    public let issues: [CloudRepositoryIssue]

    public init(
        installations: [CloudInstallation], repositories: [GitHubVaultRepository],
        issues: [CloudRepositoryIssue] = []
    ) {
        self.installations = installations
        self.repositories = repositories
        self.issues = issues
    }
}

/// A failed listing slot has no authorization capability. Retry obtains a
/// fresh list from its installation before issuing any repository request.
public struct CloudRepositoryIssue: Sendable, Equatable, Identifiable {
    public var id: String { "\(installationID)-\(offset)" }
    public let verifiedName: String?
    public let explanation: String
    let userID: Int64
    let installationID: Int64
    let repositoryID: Int64?
    let nodeID: String?
    let offset: Int
    let count: Int
    let position: Int
}

/// Persist this intent under the owner's numeric user ID before submitting it.
/// A lost POST must be reconciled with recoverCreation, never retried by name.
public struct CloudCreation: Codable, Hashable, Sendable, Identifiable {
    public let name: String
    public let isPrivate: Bool
    public let id: UUID
    public let startedAt: Date

    public init(name: String, isPrivate: Bool = true, id: UUID = UUID(), startedAt: Date = Date()) {
        self.name = name
        self.isPrivate = isPrivate
        self.id = id
        self.startedAt = startedAt
    }

    var marker: String { "ReviewPlan · " + id.uuidString.lowercased() }
}

public struct CloudHead: Codable, Hashable, Sendable {
    public let oid: String
    public let etag: String?
    public init(oid: String, etag: String? = nil) {
        self.oid = oid
        self.etag = etag
    }
}

public struct CloudCommit: Codable, Hashable, Sendable, Identifiable {
    public let oid: String
    public let tree: String
    public let parents: [String]
    public let message: String
    public let date: Date?
    public var id: String { oid }

    public init(oid: String, tree: String, parents: [String], message: String, date: Date? = nil) {
        self.oid = oid
        self.tree = tree
        self.parents = parents
        self.message = message
        self.date = date
    }
}

/// Includes special entries so the protocol validator can reject managed
/// symlinks, executables and submodules without touching unrelated paths.
public struct CloudFile: Codable, Hashable, Sendable {
    public let path: String
    public let oid: String
    public let mode: String
    public let size: Int64
    public init(path: String, oid: String, mode: String = "100644", size: Int64) {
        self.path = path
        self.oid = oid
        self.mode = mode
        self.size = size
    }
}

public struct CloudChange: Codable, Hashable, Sendable {
    public let path: String
    /// A nil oid is an explicit deletion. Only the fast path reads the staged file.
    public let oid: String?
    public let file: URL?
    public init(path: String, oid: String?, file: URL? = nil) {
        self.path = path
        self.oid = oid
        self.file = file
    }
}

public enum LFSUploadEvidence: String, Codable, Sendable {
    case alreadyPresent = "already-present"
    case uploadCompleted = "upload-completed"
    case verifyCompleted = "verify-completed"
}

public enum CloudTransportError: Error, Equatable, LocalizedError, Sendable {
    case rateLimited(until: Date)
    case headMoved, notFound, unauthorized, forbidden, unsupportedHash, identityChanged, invalidResponse
    case visibilityChanged, organizationPolicy, installationRequired, nameConflict, creationUncertain
    case creationPermission, creationValidation
    case offline, network, unsafeRoute, invalidObject, capacity, disk, incompleteTree, historyUnknown
    case rulesRejected, publicationFailed, invalidPointer, lfsQuota, lfsUnavailable, actionExpired,
        attributesConflict
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .rateLimited(let date):
            return "GitHub 暂时限流。请在 \(date.formatted(date: .abbreviated, time: .standard)) 后重试。"
        case .headMoved: return "另一台设备已更新这个分支。请重新同步并合并修改。"
        case .notFound: return "找不到仓库、分支或对象。请检查授权和仓库位置，本机资料已保留。"
        case .unauthorized: return "GitHub 登录已失效。请重新连接。"
        case .forbidden: return "没有访问所需的 GitHub 权限。请检查仓库访问范围与读写权限。"
        case .unsupportedHash: return "此仓库的对象格式不支持写入。请使用 SHA-1 格式的资料库。"
        case .identityChanged: return "账户或仓库身份与绑定不符。请重新选择资料库。"
        case .invalidResponse: return "无法验证 GitHub 的完整响应。请稍后重新检查。"
        case .visibilityChanged: return "仓库可见性已改变，已暂停发布。请检查隐私设置，公开过的历史无法自动撤回。"
        case .organizationPolicy: return "组织要求额外授权。请在 GitHub 完成单点登录或向组织申请访问。"
        case .installationRequired: return "请在 GitHub 安装应用并将这个仓库加入授权范围，然后刷新。"
        case .nameConflict: return "仓库名称已使用。请核对 GitHub 上的仓库或更换名称。"
        case .creationPermission: return "尚未取得个人建库和内容写入权限。请在 GitHub 核对授权，或选择已有仓库。"
        case .creationValidation: return "GitHub 未接受建库参数。请核对名称、可见性和账号限制后重试。"
        case .creationUncertain: return "无法确认仓库是否已创建。请先核对原仓库和安装范围，再继续初始化。"
        case .offline: return "网络已断开。已保存的资料会留在本机。"
        case .network: return "暂时无法连接到 GitHub。请检查网络并重试。"
        case .unsafeRoute: return "已阻止未经验证的网络地址或重定向。请重新核对仓库与授权。"
        case .invalidObject: return "文件长度或校验值与清单不符。请重新获取原件。"
        case .capacity: return "这次请求超过传输预算。请检查文件大小与可用空间。"
        case .disk: return "暂存文件写入失败。请检查本机可用空间和目录权限后重试。"
        case .incompleteTree: return "GitHub 返回的目录不完整。已暂停本次同步，未据此删除文件。"
        case .historyUnknown: return "无法确认远端历史。已保留待确认批次，请重新检查历史和分支。"
        case .rulesRejected: return "GitHub 分支保护规则拒绝了提交。请核对所选分支及其规则。"
        case .publicationFailed: return "GitHub 未确认发布结果。请重新检查分支，避免重复上传。"
        case .invalidPointer: return "Git LFS 指针格式或版本不受支持，无法打开原件。"
        case .lfsQuota: return "Git LFS 额度或预算不足。请由仓库所有者检查用量后再试。"
        case .lfsUnavailable: return "暂时无法取得 Git LFS 原件。请检查对象是否存在以及仓库权限。"
        case .actionExpired: return "附件的临时传输授权已过期。请重新传输。"
        case .attributesConflict: return "Git LFS 规则有未经识别的修改。请检查 .gitattributes，现有规则已保留。"
        case .http(let code): return "GitHub 暂时无法完成请求（HTTP \(code)）。请稍后重试。"
        }
    }
}

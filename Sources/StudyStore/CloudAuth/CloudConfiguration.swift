#if os(macOS)
import CryptoKit
import Foundation

/// Only these *public* values may be supplied through a file or Info.plist.
/// Tokens are bound to the exact service, GitHub client and provider mode.
public struct CloudAuthConfiguration: Codable, Equatable, Sendable {
    public let brokerURL: URL
    public let clientID: String
    public let appSlug: String
    public let eventsEnabled: Bool

    private static let publicEnvironmentKeys = [
        "REVIEWPLAN_BROKER_URL", "REVIEWPLAN_GITHUB_CLIENT_ID", "REVIEWPLAN_GITHUB_APP_SLUG",
    ]

    public static var environmentControlled: Bool {
        publicEnvironmentKeys.contains { ProcessInfo.processInfo.environment[$0] != nil }
    }

    public var installationURL: URL {
        URL(string: "https://github.com")!.appending(path: "apps/\(appSlug)/installations/new")
    }

    public static var configurationURL: URL {
        var directory = URL.applicationSupportDirectory.appending(path: "ReviewPlan", directoryHint: .isDirectory)
        if let profile = isolatedTestProfile {
            directory.append(path: profile, directoryHint: .isDirectory)
        }
        return directory.appending(path: "CloudConfiguration.json")
    }

    static var isolatedTestProfile: String? {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["REVIEW_PLAN_TEST_PROFILE"],
            let id = UUID(uuidString: raw)
        {
            return "Tests-\(id)"
        }
        #endif
        return nil
    }

    public var context: String {
        let value = ["browser-broker-v1", "github.com", clientID, appSlug, brokerURL.absoluteString].joined(
            separator: "\n")
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public init(brokerURL: String, clientID: String, appSlug: String, eventsEnabled: Bool = true) throws {
        let validLetters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_".utf8)
        let clientCharacters = validLetters.union([46])
        let validHost = clientCharacters.subtracting([95])
        let secretPrefixes = ["ghp_", "github_pat_", "gho_", "ghu_", "ghs_", "ghr_"]
        guard brokerURL.utf8.count <= 512, let url = URL(string: brokerURL, encodingInvalidCharacters: false),
            url.scheme == "https", url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
            url.port == nil || url.port == 443, let host = url.host(), host.contains("."),
            host.utf8.allSatisfy(validHost.contains),
            host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                (1...63).contains($0.utf8.count) && !$0.hasPrefix("-") && !$0.hasSuffix("-")
            }),
            url.path(percentEncoded: true).isEmpty || url.path(percentEncoded: true) == "/",
            (1...128).contains(clientID.utf8.count), clientID.utf8.allSatisfy(clientCharacters.contains),
            !secretPrefixes.contains(where: { clientID.hasPrefix($0) || appSlug.hasPrefix($0) }),
            (1...100).contains(appSlug.utf8.count), appSlug.utf8.allSatisfy(validLetters.contains),
            let base = URL(string: "https://\(host.lowercased())")
        else { throw CloudAuthError.notConfigured }
        self.brokerURL = base
        self.clientID = clientID
        self.appSlug = appSlug
        self.eventsEnabled = eventsEnabled
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            brokerURL: fields.decode(String.self, forKey: .brokerURL),
            clientID: fields.decode(String.self, forKey: .clientID),
            appSlug: fields.decode(String.self, forKey: .appSlug),
            eventsEnabled: fields.decodeIfPresent(Bool.self, forKey: .eventsEnabled) ?? true)
    }

    public func save() throws {
        guard !Self.environmentControlled else { throw CloudAuthError.configurationManaged }
        let destination = Self.configurationURL
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(self).write(to: destination, options: .atomic)
        } catch { throw CloudAuthError.configurationWrite }
    }

    public static func load() -> Self? {
        let env = ProcessInfo.processInfo.environment
        let keys = publicEnvironmentKeys
        // Never complete a partial override with fields from a different deployment.
        let overridden = environmentControlled
        if !overridden && FileManager.default.fileExists(atPath: configurationURL.path) {
            guard
                let attributes = try? configurationURL.resourceValues(forKeys: [
                    .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey,
                ]),
                attributes.isRegularFile == true, attributes.isSymbolicLink == false,
                let size = attributes.fileSize, size <= 8192,
                let data = try? Data(contentsOf: configurationURL)
            else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
        func value(_ key: String) -> String? {
            overridden ? env[key] : Bundle.main.object(forInfoDictionaryKey: key) as? String
        }
        guard let url = value(keys[0]), let client = value(keys[1]), let slug = value(keys[2]) else { return nil }
        let events =
            value("REVIEWPLAN_EVENTS_ENABLED").map { ["true", "yes", "1"].contains($0.lowercased()) } ?? true
        return try? Self(brokerURL: url, clientID: client, appSlug: slug, eventsEnabled: events)
    }
}

/// Deliberately excludes request parameters, response text and underlying transport errors.
public enum CloudAuthError: LocalizedError, Equatable, Sendable {
    case notConfigured, configurationChanged, accountMismatch, reauthorizationRequired, serviceUnavailable
    case keychain, invalidResponse, invalidCallback, signInInProgress, rateLimited, subscriptionDenied
    case logoutUnconfirmed, refreshInProgress, configurationManaged, configurationWrite, identityUnavailable

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "请先在设置中填写可信的认证服务地址、GitHub App 的客户端 ID 和应用名称。仍可在本机学习和保存。"
        case .configurationManaged: return "启动配置已指定认证服务。请退出应用并调整启动配置。"
        case .configurationWrite: return "无法保存认证设置。请检查本机可用空间和应用目录权限。"
        case .configurationChanged: return "认证配置已更改。旧凭据已停用，请退出原会话并重新连接 GitHub。"
        case .identityUnavailable: return "GitHub 暂时无法核对登录身份。请检查授权和组织策略后重试。"
        case .accountMismatch: return "此资料库属于另一个 GitHub 账号。请使用原账号重新登录。"
        case .reauthorizationRequired: return "GitHub 登录已失效或刷新结果无法确认。请重新登录，已保存的资料和待同步修改都会保留。"
        case .serviceUnavailable: return "暂时无法连接认证或通知服务，请检查网络。现有本机资料不受影响。"
        case .keychain: return "无法读取或更新钥匙串。请解锁登录钥匙串、核对授权后重试。"
        case .invalidResponse: return "认证服务返回的数据无法验证。请核对服务配置后重试。"
        case .invalidCallback: return "登录请求已过期或返回的会话不匹配。请重新发起登录。"
        case .signInInProgress: return "已有登录窗口，请先在该窗口完成或取消登录。"
        case .rateLimited: return "认证请求过于频繁，请稍后重试。"
        case .subscriptionDenied: return "无法验证通知权限。请核对所选仓库、分支和 GitHub App 授权。"
        case .logoutUnconfirmed: return "已清除本机登录。服务暂时不可用，无法确认远端会话已注销，必要时请在 GitHub 撤销授权。"
        case .refreshInProgress: return "登录凭据正在刷新，请稍后重试。"
        }
    }
}

public struct CloudAccount: Equatable, Sendable {
    /// Public configuration fingerprint and an opaque local login identity.
    /// Neither value authorizes HTTP calls. Never send them as a bearer.
    public let credentialContext: String
    public let sessionID: String
    public let userID: Int64
    public let login: String
    public let expiresAt: Date
    public let requiresReauthorization: Bool
}

public struct CloudSubscription: Codable, Equatable, Sendable {
    public let installationID: Int64
    public let repositoryID: Int64
    public let branch: String

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.installationID == rhs.installationID && lhs.repositoryID == rhs.repositoryID
            && lhs.branch.utf8.elementsEqual(rhs.branch.utf8)
    }

    public init(installationID: Int64, repositoryID: Int64, branch: String) {
        self.installationID = installationID
        self.repositoryID = repositoryID
        self.branch = branch
    }
}

public struct CloudEvent: Equatable, Decodable, Sendable {
    public let kind: String
    public let repositoryID: Int64?
    public let ref: String?

    init(kind: String, repositoryID: Int64? = nil, ref: String? = nil) {
        self.kind = kind
        self.repositoryID = repositoryID
        self.ref = ref
    }
}
#endif

#if os(macOS)
import CryptoKit
import Foundation

/// Only these *public* values may be supplied through a file or Info.plist.
/// Tokens are bound to the exact service, GitHub client and provider mode.
public struct CloudAuthConfiguration: Codable, Equatable, Sendable {
    // This registration is public. No GitHub App private key, client secret,
    // personal access token or authorization code belongs in the bundle.
    public static let github = Self()
    public let brokerURL: URL?
    public var usesDeviceFlow: Bool { brokerURL == nil }

    private init() {
        brokerURL = nil
        clientID = "Iv23litChIqQaJXRKAvi"
        appSlug = "reviewplan"
        eventsEnabled = false
    }
    public let clientID: String
    public let appSlug: String
    public let eventsEnabled: Bool

    private static let publicEnvironmentKeys = [
        "REVIEWPLAN_BROKER_URL", "REVIEWPLAN_GITHUB_CLIENT_ID", "REVIEWPLAN_GITHUB_APP_SLUG",
    ]

    // Production and beta have always shared this identity. Internal apps
    // must not even query production credentials in the login keychain.
    static func credentialService(_ service: String, bundleID: String? = Bundle.main.bundleIdentifier) -> String {
        guard bundleID != "io.github.airanluo-dot.ReviewPlan" else { return service }
        switch bundleID {
        case "io.github.airanluo-dot.ReviewPlan.Dev": return service + ".Dev"
        case "io.github.airanluo-dot.ReviewPlan.Tests": return service + ".Tests"
        default: return service + ".Tools"
        }
    }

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
        let fields: [String]
        if let brokerURL {
            // Keep the deployed broker fingerprint byte-for-byte unchanged.
            fields = ["browser-broker-v1", "github.com", clientID, appSlug, brokerURL.absoluteString]
        } else {
            fields = ["github-device-v1", "github.com", clientID, appSlug]
        }
        let value = fields.joined(separator: "\n")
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
        let client = try fields.decode(String.self, forKey: .clientID)
        let slug = try fields.decode(String.self, forKey: .appSlug)
        let events = try fields.decodeIfPresent(Bool.self, forKey: .eventsEnabled) ?? true
        if let service = try fields.decodeIfPresent(String.self, forKey: .brokerURL) {
            try self.init(brokerURL: service, clientID: client, appSlug: slug, eventsEnabled: events)
        } else {
            guard client == Self.github.clientID, slug == Self.github.appSlug, !events else {
                throw CloudAuthError.notConfigured
            }
            self = .github
        }
    }

    /// An explicit selection preserves the user's last custom deployment
    /// without ever using its address or identifiers in direct mode.
    private struct Selection: Codable {
        let schema: Int
        let useGitHub: Bool
        let custom: CloudAuthConfiguration?
    }

    static func readSelection(at url: URL) throws -> (active: Self, custom: Self?)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try FileTree.readFile(url, limit: 8192)
        if let choice = try? JSONDecoder().decode(Selection.self, from: data) {
            guard choice.schema == 1, choice.useGitHub, choice.custom?.usesDeviceFlow != true else {
                throw CloudAuthError.notConfigured
            }
            return (.github, choice.custom)
        }
        // Configurations created before 0.1.1 are ordinary broker JSON.
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard !value.usesDeviceFlow else { throw CloudAuthError.notConfigured }
        return (value, value)
    }

    func writeSelection(to destination: URL) throws {
        let encoder = JSONEncoder()
        let body: Data
        if usesDeviceFlow {
            let previous = try Self.readSelection(at: destination)?.custom
            body = try encoder.encode(Selection(schema: 1, useGitHub: true, custom: previous))
        } else {
            body = try encoder.encode(self)
        }
        try FileTree.ensure(destination.deletingLastPathComponent())
        try body.write(to: destination, options: .atomic)
    }

    public func save() throws {
        guard !Self.environmentControlled else { throw CloudAuthError.configurationManaged }
        do { try writeSelection(to: Self.configurationURL) } catch { throw CloudAuthError.configurationWrite }
    }

    public static var savedService: Self? {
        if environmentControlled { return load() }
        return try? readSelection(at: configurationURL)?.custom
    }

    public static func load() -> Self? {
        let environment = ProcessInfo.processInfo.environment
        let keys = publicEnvironmentKeys
        let managed = environmentControlled
        if !managed {
            do {
                if let saved = try readSelection(at: configurationURL) { return saved.active }
            } catch {
                // A damaged service file must not silently switch providers.
                return nil
            }
        }
        func value(_ key: String) -> String? {
            managed ? environment[key] : Bundle.main.object(forInfoDictionaryKey: key) as? String
        }
        if !managed && keys.allSatisfy({ value($0) == nil }) { return .github }
        guard let url = value(keys[0]), let client = value(keys[1]), let slug = value(keys[2]) else { return nil }
        let events =
            value("REVIEWPLAN_EVENTS_ENABLED").map { ["true", "yes", "1"].contains($0.lowercased()) } ?? true
        return try? Self(brokerURL: url, clientID: client, appSlug: slug, eventsEnabled: events)
    }
}

/// Deliberately excludes request parameters, response text and underlying transport errors.
public enum CloudAuthError: LocalizedError, Equatable, Sendable {
    case deviceDisabled, deviceExpired, deviceDenied, deviceRegistration, deviceUnavailable, deviceCodeInvalid
    case notConfigured, configurationChanged, accountMismatch, reauthorizationRequired, serviceUnavailable
    case keychain, invalidResponse, invalidCallback, signInInProgress, rateLimited, subscriptionDenied
    case logoutUnconfirmed, refreshInProgress, configurationManaged, configurationWrite, identityUnavailable

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "认证设置无效，请在高级设置中核对自定义服务。"
        case .deviceDisabled: return "GitHub 尚未启用此应用的设备授权。"
        case .deviceRegistration: return "GitHub 未识别此应用，请检查是否有新版 ReviewPlan。"
        case .deviceExpired: return "设备码已过期，请重新登录。"
        case .deviceDenied: return "GitHub 授权已取消。"
        case .deviceUnavailable: return "无法连接 GitHub，请检查网络后重试。"
        case .deviceCodeInvalid: return "无法验证 GitHub 设备授权信息，请重新登录。"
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

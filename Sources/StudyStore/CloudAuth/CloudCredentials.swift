#if os(macOS)
import Darwin
import Foundation
import Security

/// Decoded only from a trusted broker response or the device keychain. All
/// absolute times in the broker contract are integer seconds since UNIX epoch.
struct CloudTokenBundle: Codable, Equatable, Sendable {
    let userID: Int64
    let login: String
    let accessToken: String
    let refreshToken: String
    let session: String
    let generation: Int64
    let expiresAt: Int64
    let refreshExpiresAt: Int64
    let sessionExpiresAt: Int64

    func validate() throws {
        guard userID > 0, generation >= 0, generation < Int64.max,
            expiresAt > 0, refreshExpiresAt > 0, sessionExpiresAt > 0,
            (1...100).contains(login.utf8.count),
            login.utf8.allSatisfy({ (33...126).contains($0) }),
            Self.validSecret(session), accessToken != refreshToken
        else { throw CloudAuthError.invalidResponse }
        do {
            try GitHubSource.validate(token: accessToken)
            try GitHubSource.validate(token: refreshToken)
        } catch { throw CloudAuthError.invalidResponse }
    }

    static func validSecret(_ value: String) -> Bool {
        value.utf8.count == 43
            && value.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || byte == 45 || byte == 95
            }
    }
}

struct CloudCredential: Codable, Equatable, Sendable {
    let context: String
    let tokens: CloudTokenBundle
    var refreshing: UUID?
    var awaitingAck: UUID?
    var mustReconnect = false
    // Optional so broker records and older keychain payloads remain compatible.
    var deviceRefreshStarted: Int64?
    var needsIdentityProof: Bool?

    /// The broker keeps the session stable across normal token rotations.
    /// Domain separation keeps this local identifier distinct from the server's
    /// session lookup key and requires no migration of existing Keychain records.
    var sessionID: String {
        let local = ["ReviewPlan.local-login.v1", context, String(tokens.userID), tokens.session]
        return Digest.of(Data(local.joined(separator: "\u{0}").utf8))
    }

    func requiresLogin(at now: Int64) -> Bool {
        mustReconnect
            || ((tokens.expiresAt <= now || refreshing != nil)
                && min(tokens.refreshExpiresAt, tokens.sessionExpiresAt) <= now)
    }
}

protocol CloudCredentialStore: Sendable {
    func read() throws -> CloudCredential?
    func replace(_ expected: CloudCredential?, with next: CloudCredential?) throws
}

/// One nonsynchronizing generic password for the device's currently selected
/// account. A process lock protects read/compare/update across multiple app
/// instances. No credentials or operation IDs ever enter the lock file.
struct CloudKeychain: CloudCredentialStore {
    let account: String
    let lock: URL

    init(
        account: String = CloudAuthConfiguration.isolatedTestProfile ?? "device",
        lock: URL = CloudAuthConfiguration.configurationURL.deletingLastPathComponent()
            .appending(path: "CloudCredential.lock")
    ) {
        self.account = account
        self.lock = lock
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: CloudAuthConfiguration.credentialService(
                "io.github.airanluo-dot.ReviewPlan.BrowserBroker.v1"),
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read() throws -> CloudCredential? {
        var lookup = query
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let raw = result as? Data,
            let item = try? JSONDecoder().decode(CloudCredential.self, from: raw)
        else { throw CloudAuthError.keychain }
        try item.tokens.validate()
        return item
    }

    func replace(_ expected: CloudCredential?, with next: CloudCredential?) throws {
        do {
            try FileManager.default.createDirectory(
                at: lock.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch { throw CloudAuthError.keychain }
        let fd = open(lock.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd != -1 else { throw CloudAuthError.keychain }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CloudAuthError.keychain }
        defer { _ = flock(fd, LOCK_UN) }
        guard try read() == expected else { throw CloudAuthError.refreshInProgress }
        guard let next else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudAuthError.keychain }
            return
        }
        try next.tokens.validate()
        let data = try JSONEncoder().encode(next)
        let status: OSStatus
        if expected == nil {
            var item = query
            item[kSecAttrLabel as String] = "ReviewPlan · GitHub 同步"
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        } else {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw CloudAuthError.keychain }
    }
}
#endif

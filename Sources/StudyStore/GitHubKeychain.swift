#if os(macOS)
import CryptoKit
import Foundation
import Security

/// Synchronous Security calls may prompt the user. Invoke only on explicit user action,
/// off the main thread. This helper is intentionally separate from the HTTP client.
public enum GitHubKeychain {
    public static func read(_ source: GitHubSource) throws -> String? {
        var query = match(source)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
            let value = String(data: data, encoding: .utf8)
        else { throw GitHubError.keychain }
        try GitHubSource.validate(token: value)
        return value
    }

    public static func save(_ token: String?, for source: GitHubSource) throws {
        let query = match(source)
        guard let token else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw GitHubError.keychain }
            return
        }
        try GitHubSource.validate(token: token)
        let changes = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = Data(token.utf8)
            item[kSecAttrLabel as String] = "ReviewPlan · GitHub"
            status = SecItemAdd(item as CFDictionary, nil)
            // Another window may have added this source after our first update.
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw GitHubError.keychain }
    }

    private static func match(_ source: GitHubSource) -> [String: Any] {
        // No provisioning profile needed for the macOS login keychain, including ad hoc builds.
        // Keep the service stable across builds and avoid disclosing private paths in attributes.
        let account = SHA256.hash(data: Data(source.key.utf8)).map { String(format: "%02x", $0) }.joined()
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: CloudAuthConfiguration.credentialService("ReviewPlan.GitHub.v1"),
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }
}
#endif

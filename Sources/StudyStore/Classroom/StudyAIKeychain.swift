#if os(macOS)
import Foundation
import Security

/// Login Keychain, scoped to this app variant and the complete endpoint.
/// It is intentionally separate from every GitHub credential and backup.
public enum StudyAIKeychain {
    private static func query(_ endpoint: StudyAIEndpoint) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: CloudAuthConfiguration.credentialService("ReviewPlan.StudyModel.v1"),
            kSecAttrAccount as String: Digest.of(Data(endpoint.url.absoluteString.utf8)),
            kSecAttrSynchronizable as String: false,
        ]
    }

    public static func read(_ endpoint: StudyAIEndpoint) throws -> String? {
        var request = query(endpoint)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data, let key = String(data: bytes, encoding: .utf8)
        else { throw StudyAIError.credential }
        try StudyAIService.checkKey(key)
        return key
    }

    public static func store(_ key: String?, for endpoint: StudyAIEndpoint) throws {
        let item = query(endpoint)
        guard let key else {
            let status = SecItemDelete(item as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw StudyAIError.credential }
            return
        }
        try StudyAIService.checkKey(key)
        let value = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var full = item
            full[kSecValueData as String] = Data(key.utf8)
            full[kSecAttrLabel as String] = "ReviewPlan · 学习模型"
            status = SecItemAdd(full as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StudyAIError.credential }
    }
}
#endif

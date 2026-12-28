#if os(macOS)
import Foundation
import Security

/// Only a person entering a public HTTPS link can opt in. GitHub download
/// actions, requests and responses are not accepted by this interface.
protocol DownloadSourceKeeping: Sendable {
    func read(_ id: UUID, owner: DownloadOwner) throws -> PublicDownloadLink?
    func replace(_ id: UUID, owner: DownloadOwner, with source: PublicDownloadLink?) throws
}

struct DownloadLinkKeychain: DownloadSourceKeeping {
    private func query(_ id: UUID, _ owner: DownloadOwner) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: CloudAuthConfiguration.credentialService(
                "io.github.airanluo-dot.ReviewPlan.PublicLink.v1.") + owner.key,
            kSecAttrAccount as String: id.uuidString.lowercased(),
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read(_ id: UUID, owner: DownloadOwner) throws -> PublicDownloadLink? {
        var match = query(id, owner)
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        match[kSecReturnData as String] = true
        var result: CFTypeRef?
        let code = SecItemCopyMatching(match as CFDictionary, &result)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = result as? Data, data.count <= 17 << 10,
            let address = String(data: data, encoding: .utf8),
            let source = try? PublicDownloadLink(address)
        else { throw DownloadJobError.linkKeychain }
        return source
    }

    func replace(_ id: UUID, owner: DownloadOwner, with source: PublicDownloadLink?) throws {
        let match = query(id, owner)
        guard let source else {
            let code = SecItemDelete(match as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw DownloadJobError.linkKeychain }
            return
        }
        let bytes = Data(source.url.absoluteString.utf8)
        guard bytes.count <= 17 << 10 else { throw DownloadJobError.linkKeychain }
        let value = [kSecValueData as String: bytes]
        var code = SecItemUpdate(match as CFDictionary, value as CFDictionary)
        if code == errSecItemNotFound {
            var item = match
            item[kSecValueData as String] = bytes
            item[kSecAttrLabel as String] = "ReviewPlan · 未完成的手工下载"
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            code = SecItemAdd(item as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw DownloadJobError.linkKeychain }
    }
}
#endif

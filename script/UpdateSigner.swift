// Offline release utility. The private signing key never enters the build,
// the app, the feed, terminal output or a temporary file.
import CryptoKit
import Foundation
import Security

@main
enum UpdateSigner {
    enum Failure: Error { case arguments, keyUnavailable, mismatch, unsafePackage }
    static let service = "io.github.airanluo-dot.ReviewPlan.ReleaseSigning.v1"
    static let account = "stable-macos-arm64"

    static func signingKey(create: Bool) throws -> Curve25519.Signing.PrivateKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let raw = result as? Data {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
        }
        guard status == errSecItemNotFound && create else { throw Failure.keyUnavailable }
        let key = Curve25519.Signing.PrivateKey()
        var record = query
        record[kSecAttrLabel as String] = "ReviewPlan · 软件更新发布签名"
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        record[kSecValueData as String] = key.rawRepresentation
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw Failure.keyUnavailable }
        return key
    }

    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--initialize"] {
            print(try signingKey(create: true).publicKey.rawRepresentation.base64EncodedString())
            return
        }
        guard args.count == 6, args[0] == "--sign", let version = SoftwareVersion(args[1]) else {
            throw Failure.arguments
        }
        let zip = URL(fileURLWithPath: args[2]), notes = URL(fileURLWithPath: args[3])
        let output = URL(fileURLWithPath: args[4])
        let key = try signingKey(create: false)
        guard key.publicKey.rawRepresentation.base64EncodedString() == args[5],
            args[5] == SoftwareRelease.publicKey
        else { throw Failure.mismatch }
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        let changes = try String(contentsOf: notes, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard zip.lastPathComponent == version.archiveName,
            data.count > 0, data.count <= 128 << 20, !changes.isEmpty, changes.utf8.count <= 8192
        else { throw Failure.unsafePackage }
        let record: [String: Any] = [
            "schema": 2, "app": SoftwareRelease.bundleID, "channel": version.channel.rawValue,
            "architecture": "arm64",
            "version": version.description, "minimumMacOS": 27, "tag": version.tag,
            "asset": zip.lastPathComponent, "length": data.count, "changes": changes,
            "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
        ]
        let payload = try JSONSerialization.data(
            withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
        let signature = try key.signature(for: payload)
        guard key.publicKey.isValidSignature(signature, for: payload) else { throw Failure.mismatch }
        let envelope = ["payload": payload.base64EncodedString(), "signature": signature.base64EncodedString()]
        let dataToPublish = try JSONSerialization.data(
            withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys])
        let signed = try SoftwareRelease.verified(dataToPublish)
        try signed.validateArchive(data)
        try dataToPublish.write(to: output, options: .withoutOverwriting)
        print("Signed ReviewPlan \(version.displayName), \(data.count) archive bytes")
    }
}

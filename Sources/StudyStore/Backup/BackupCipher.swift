import Foundation
import StudyCore

#if os(macOS)
import CommonCrypto
import CryptoKit
#else
import COpenSSL
#endif

/// A fresh 128-bit salt gives each archive a new key. The header and frame
/// number are authenticated on every call. A frame number is used just once.
struct BackupCipher {
    static let rejected = ContentError("备份", "口令错误，或加密备份已损坏。未替换现有资料。")
    static let invalid = ContentError("备份", "加密备份不完整、格式错误或版本不受支持。")
    static let iterations = 600_000

    #if os(macOS)
    private let key: SymmetricKey
    #else
    private let key: [UInt8]
    #endif
    private let header: Data
    private var counter: UInt64 = 0

    init(password: String, salt: Data, header: Data) throws {
        let password = password.precomposedStringWithCanonicalMapping
        guard (1...4096).contains(password.utf8.count), salt.count == 16 else { throw Self.rejected }
        var derived = [UInt8](repeating: 0, count: 32)
        let bytes = Array(salt)
        let status = password.withCString { buffer in
            #if os(macOS)
            return CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), buffer, password.utf8.count, bytes, bytes.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(Self.iterations), &derived, 32)
                == 0
            #else
            return rp_backup_derive(
                buffer, Int32(password.utf8.count), bytes, Int32(bytes.count), Int32(Self.iterations), &derived)
                == 1
            #endif
        }
        guard status else { throw Self.rejected }
        #if os(macOS)
        key = SymmetricKey(data: derived)
        #else
        key = derived
        #endif
        self.header = header
    }

    /// The output of seal is ciphertext followed by the standard 16-byte tag.
    /// The record length includes the tag and is checked before any allocation.
    mutating func transform(_ data: Data, sealing: Bool) throws -> Data {
        let size = data.count - (sealing ? 0 : 16)
        guard (1...EncryptedBackup.maximumFrame).contains(size), counter < UInt32.max else {
            throw Self.invalid
        }
        let nonceBytes = Data("RPB1".utf8) + counter.backupBytes
        let aad = header + counter.backupBytes + UInt32(size + 16).backupBytes
        counter += 1
        #if os(macOS)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        if sealing {
            let box = try AES.GCM.seal(data, using: key, nonce: nonce, authenticating: aad)
            return box.ciphertext + box.tag
        }
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: data.prefix(size), tag: data.suffix(16))
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch { throw Self.rejected }
        #else
        var tag = sealing ? [UInt8](repeating: 0, count: 16) : Array(data.suffix(16))
        var output = [UInt8](repeating: 0, count: size + 16)
        let result = data.withUnsafeBytes { input in
            rp_backup_gcm(
                sealing ? 1 : 0, key, Array(nonceBytes), Array(aad), Int32(aad.count),
                input.bindMemory(to: UInt8.self).baseAddress, Int32(size), &output, &tag)
        }
        guard result == 1 else { throw Self.rejected }
        return Data(output.prefix(size)) + (sealing ? Data(tag) : Data())
        #endif
    }
}

extension FixedWidthInteger {
    var backupBytes: Data {
        withUnsafeBytes(of: bigEndian) { Data($0) }
    }
}

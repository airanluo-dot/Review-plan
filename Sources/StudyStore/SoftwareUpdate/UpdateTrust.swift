#if os(macOS)
import CryptoKit
import Foundation

/// This file is shared by the sandboxed application, the embedded installer
/// and the offline verifier. Neither an API response nor a repository file
/// can select a signing key, executable, archive URL or installation path.
public struct SoftwareRelease: Codable, Sendable, Equatable {
    public static let bundleID = "io.github.airanluo-dot.ReviewPlan"
    public static let publicKey = "usQi4am3oxgbo2K1OuvWPHkWqtPMr7mjA63m7YIS3Xo="
    public static let serviceID = bundleID + ".UpdateInstaller"
    public static let maximumBytes = 128 << 20
    public static let feedLimit = 32 << 10

    public let schema: Int
    public let app: String
    public let channel: String
    public let architecture: String
    public let version: String
    public let build: Int
    public let minimumMacOS: Int
    public let tag: String
    public let asset: String
    public let length: Int64
    public let sha256: String
    public let changes: String

    public var title: String { "ReviewPlan \(version)（构建 \(build)）" }
    public var page: URL? {
        URL(string: "https://github.com/airanluo-dot/ReviewPlan/releases/tag/" + tag)
    }

    struct Envelope: Codable {
        let payload: Data
        let signature: Data
    }

    public static func verified(_ data: Data) throws -> Self {
        try verified(data, key: publicKey)
    }

    static func verified(_ data: Data, key: String) throws -> Self {
        guard data.count <= feedLimit, let keyData = Data(base64Encoded: key),
            let pinned = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
            let box = try? JSONDecoder().decode(Envelope.self, from: data), box.signature.count == 64,
            pinned.isValidSignature(box.signature, for: box.payload)
        else { throw SoftwareUpdateFailure.signature }
        guard let item = try? JSONDecoder().decode(Self.self, from: box.payload),
            item.schema == 1, item.app == bundleID, item.channel == "stable", item.architecture == "arm64",
            (7...999_999_999).contains(item.build), (27...99).contains(item.minimumMacOS),
            item.version.range(of: #"^[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?\z"#, options: .regularExpression)
                != nil,
            item.tag == "v\(item.version)-build\(item.build)",
            item.asset == "ReviewPlan-\(item.version)-build\(item.build)-macOS27-arm64.zip",
            (1...Int64(maximumBytes)).contains(item.length),
            item.sha256.utf8.count == 64,
            item.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            !item.changes.isEmpty, item.changes.utf8.count <= 8192,
            !item.changes.unicodeScalars.contains(where: {
                ($0.value < 32 && $0 != "\n") || (0x202A...0x202E).contains($0.value)
                    || (0x2066...0x2069).contains($0.value)
            })
        else { throw SoftwareUpdateFailure.manifest }
        return item
    }

    public func requireNewer(
        than installed: Int, system: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    )
        throws
    {
        guard installed > 0, build > installed else { throw SoftwareUpdateFailure.notNewer }
        guard system >= minimumMacOS else { throw SoftwareUpdateFailure.system }
    }

    public func validateArchive(_ bytes: Data) throws {
        guard bytes.count == length,
            SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == sha256
        else {
            throw SoftwareUpdateFailure.archive
        }
    }
}

public enum SoftwareUpdateFailure: Int, LocalizedError, Sendable {
    case signature = 1, manifest, archive, system, notNewer, source, network, unavailable, permissions
    case notInstalled, busy, invalidApp, launch, insufficientSpace, interrupted, rollback, package, unsaved
    case uncertain
    public var errorDescription: String? {
        switch self {
        case .signature: "未能验证版本签名。已停止更新，请稍后重试。"
        case .manifest: "版本信息不完整或与此应用不匹配。"
        case .archive: "安装包校验失败，请重新下载。"
        case .system: "这个版本需要较新的 macOS，当前版本可以继续使用。"
        case .notNewer: "安装包不是更新的版本，已停止安装。"
        case .source: "下载地址不属于 ReviewPlan 的发布渠道，已拒绝连接。"
        case .network: "暂时无法连接更新服务。请检查网络后重试。"
        case .unavailable: "暂时没有可验证的更新信息，请稍后再试。"
        case .permissions: "没有权限替换应用。请从发布页下载并在访达中完成安装。"
        case .notInstalled: "请先把 ReviewPlan 拖到“应用程序”或可写的本机文件夹，再检查更新。"
        case .busy: "请先完成正在进行的操作，再安装更新。"
        case .invalidApp: "应用身份、签名或系统权限不符合要求，已停止更新。"
        case .launch: "新版启动失败，已恢复原版本。"
        case .insufficientSpace: "磁盘空间不足，请释放空间后重试。"
        case .interrupted: "安装服务没有完成操作，已保留资料，请重新检查版本。"
        case .rollback: "自动恢复未完成。请保留现有应用和资料，从官方发布页重新安装。"
        case .package: "无法准备已下载的安装包，请重新下载或使用发布页。"
        case .unsaved: "还有未保存的编辑或输入，请先处理后再更新。"
        case .uncertain: "应用已被移动或替换。请重新打开 ReviewPlan 后再检查更新。"
        }
    }
}

@objc(ReviewPlanUpdateInstalling)
public protocol UpdateInstalling {
    // No paths, command-line arguments, or requests to perform generic file
    // operations cross this interface. The host sends only a signed release.
    func install(
        _ envelope: Data, archive: Data, inBackground: Bool,
        reply: @escaping (Int) -> Void)
}
#endif

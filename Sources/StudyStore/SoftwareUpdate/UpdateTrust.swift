#if os(macOS)
import CryptoKit
import Foundation

/// Canonical public version. The bundle, release tag, manifest and asset
/// all use this one value. A numeric beta precedes the same stable version.
public struct SoftwareVersion: Comparable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let beta: Int?

    public init?(_ input: String) {
        guard input.utf8.count <= 32 else { return nil }
        let values = input.components(separatedBy: "-beta.")
        let parts = values[0].components(separatedBy: ".")
        func number(_ text: String, digits: Int) -> Int? {
            guard (1...digits).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
                text == "0" || !text.hasPrefix("0")
            else { return nil }
            return Int(text)
        }
        guard (1...2).contains(values.count), parts.count == 3,
            let major = number(parts[0], digits: 4), let minor = number(parts[1], digits: 4),
            let patch = number(parts[2], digits: 4)
        else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
        if values.count == 2 {
            guard let sequence = number(values[1], digits: 6), sequence > 0 else { return nil }
            beta = sequence
        } else {
            beta = nil
        }
        guard description == input else { return nil }
    }

    public init?(bundleInfo info: [String: Any]) {
        guard let actual = info["ReviewPlanReleaseVersion"] as? String else { return nil }
        self.init(actual)
        guard info["CFBundleShortVersionString"] as? String == core,
            info["CFBundleVersion"] as? String == core
        else { return nil }
    }

    public var core: String { "\(major).\(minor).\(patch)" }
    public var description: String { core + (beta.map { "-beta.\($0)" } ?? "") }
    public var displayName: String { core + (beta.map { " · Beta \($0)" } ?? " · 正式版") }
    public var channel: SoftwareChannel { beta == nil ? .stable : .beta }
    public var tag: String { "v" + description }
    public var archiveName: String { "ReviewPlan-\(description)-macOS27-arm64.zip" }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch, lhs.beta ?? Int.max)
            < (rhs.major, rhs.minor, rhs.patch, rhs.beta ?? Int.max)
    }
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard let version = Self(try value.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid release version")
        }
        self = version
    }
    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(description)
    }
}

public enum SoftwareChannel: String, Codable, CaseIterable, Sendable {
    case stable, beta
    public var title: String { self == .stable ? "正式版" : "Beta 版" }
    public func accepts(_ version: SoftwareVersion) -> Bool { self == .beta || version.beta == nil }
}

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
    public let channel: SoftwareChannel
    public let architecture: String
    public let version: SoftwareVersion
    public let minimumMacOS: Int
    public let tag: String
    public let asset: String
    public let length: Int64
    public let sha256: String
    public let changes: String

    public var title: String { "ReviewPlan \(version.displayName)" }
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
            item.schema == 2, item.app == bundleID, item.channel == item.version.channel,
            item.architecture == "arm64",
            (27...99).contains(item.minimumMacOS),
            item.tag == item.version.tag, item.asset == item.version.archiveName,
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
        than installed: SoftwareVersion, system: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    )
        throws
    {
        guard version > installed else { throw SoftwareUpdateFailure.notNewer }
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
        _ envelope: Data, archive: Data, inBackground: Bool, allowBeta: Bool,
        reply: @escaping (Int) -> Void)
}
#endif

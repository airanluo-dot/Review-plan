import Foundation
import StudyCore

/// Only the public location participates in coding, merging and backup. A credential never does.
public struct GitHubSource: Codable, Equatable, Sendable {
    public let repository: String
    public let ref: String
    public let path: String

    /// GitHub resolves owner/repository case-insensitively, but branch and tree paths are exact.
    public var key: String {
        "github://\(repository)?ref=\(Self.escaped(ref))&path=\(Self.escaped(path))"
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        // Swift String equality folds canonical Unicode equivalents. Git's names are byte-exact.
        lhs.repository == rhs.repository && lhs.ref.utf8.elementsEqual(rhs.ref.utf8)
            && lhs.path.utf8.elementsEqual(rhs.path.utf8)
    }

    public init(repository: String, ref: String = "main", path: String = "content") throws {
        guard repository.utf8.count <= 140 else { throw GitHubError.repository }
        let parts = repository.components(separatedBy: "/")
        guard parts.count == 2,
            (1...39).contains(parts[0].utf8.count), (1...100).contains(parts[1].utf8.count),
            parts[0].utf8.allSatisfy({ Self.nameBytes.contains($0) && $0 != 46 }),
            parts[1].utf8.allSatisfy(Self.nameBytes.contains),
            parts[1] != ".", parts[1] != "..", !parts[1].lowercased().hasSuffix(".git")
        else {
            throw GitHubError.repository
        }
        guard (1...255).contains(ref.utf8.count), !ref.hasPrefix("-"), !ref.contains(".."),
            !ref.contains("@{"), ref != "@",
            ref.rangeOfCharacter(
                from: CharacterSet(charactersIn: "~^?*[\\:").union(.whitespacesAndNewlines)
                    .union(.controlCharacters)) == nil,
            ref.components(separatedBy: "/").allSatisfy({
                !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".lock") && !$0.hasSuffix(".")
            })
        else {
            throw GitHubError.ref
        }
        if !path.isEmpty {
            guard path.utf8.count <= 960, (try? ContentPath.validate(path)) != nil else { throw GitHubError.path }
            guard !path.components(separatedBy: "/").contains(where: ContentPath.ignored) else {
                throw GitHubError.path
            }
        }
        self.repository = repository.lowercased()
        self.ref = ref
        self.path = path
    }

    // Revalidate persisted settings before they can influence URLs or Keychain lookups.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            repository: fields.decode(String.self, forKey: .repository),
            ref: fields.decode(String.self, forKey: .ref),
            path: fields.decode(String.self, forKey: .path))
    }

    private static let nameBytes = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.".utf8)
    static func escaped(_ text: String) -> String {
        text.utf8.map { nameBytes.contains($0) ? String(UnicodeScalar($0)) : String(format: "%%%02X", $0) }.joined()
    }

    static func validate(token: String) throws {
        guard (1...1024).contains(token.utf8.count),
            token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw GitHubError.token }
    }
}

public struct GitHubSnapshot: Sendable {
    public let files: [String: Data]
    public let revision: String
}

/// Deliberately omit server messages, request URLs, transport errors and credentials.
enum GitHubError: LocalizedError, Equatable {
    case repository, ref, path, token, keychain, unauthorized, unavailable, rateLimited
    case redirect, offline, network, http(Int), malformed, truncated, tooLarge, unsafeEntry, empty, damaged

    var errorDescription: String? {
        let reason: String
        switch self {
        case .repository: return "仓库请填写「所有者/仓库名」，不含网址、令牌或 .git 后缀。"
        case .ref: return "请填写有效分支名或完整提交 SHA。"
        case .path: return "请检查资料子目录是否存在，名称及大小写必须与仓库一致。"
        case .token: return "令牌为空或含不支持的字符。请重新输入，公开源可不提供令牌。"
        case .keychain: return "无法访问钥匙串。请解锁登录钥匙串或检查授权，再重试。"
        case .unauthorized: reason = "无法读取私有资料或授权已失效。请检查令牌和仓库内容读取权限。"
        case .unavailable: reason = "找不到 GitHub 仓库或版本。请检查来源和私有仓库授权。"
        case .rateLimited: reason = "GitHub 请求次数已达上限。请稍后重试或使用有读取权限的令牌。"
        case .redirect: reason = "已阻止 GitHub 重定向。若仓库已改名，请确认并手动更改来源。"
        case .offline: reason = "当前离线。请在联网后重试。"
        case .network: reason = "无法安全连接到 GitHub。请检查网络后重试。"
        case .http(let status): reason = "GitHub 暂时无法提供资料（HTTP \(status)）。请检查来源或稍后重试。"
        case .malformed: reason = "GitHub 返回的数据不完整或格式无法识别。请检查来源后重试。"
        case .truncated: reason = "GitHub 只返回了部分目录。请缩小资料范围后重试。"
        case .tooLarge: reason = "GitHub 快照超过安全上限。请缩小资料范围或改用本地导入。"
        case .unsafeEntry: reason = "资料目录含链接、特殊文件、冲突名称或异常路径。请修正后重试。"
        case .empty: reason = "远端目录没有可用资料。请检查目录或分支。"
        case .damaged: reason = "远端文件与清单不一致或仅为 Git LFS 指针。请检查原件后重试。"
        }
        return reason + "现有本地资料已保留。"
    }
}

import AppKit
import LocalAuthentication
import Security
import StudyCanvas
import StudyCore
import StudyStore

struct BackupFolder: Codable, Sendable {
    let name: String
    private let bookmark: Data
    private let identity: String

    static func check(_ folder: URL) throws {
        try BackupLocation.check(folder)
        do { try LibraryLocation.checkDownloadFolder(folder) } catch {
            throw ContentError("备份位置", "备份必须保存在所有资料库和私人记录目录以外。")
        }
    }

    init(_ url: URL) throws {
        try Self.check(url)
        name = url.lastPathComponent
        identity = try CloudRelocation.directoryID(url)
        bookmark = try url.bookmarkData(
            options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve() throws -> URL {
        var stale = false
        let error = ContentError("备份位置", "请连接原磁盘并重新选择备份文件夹。没有写入其他位置。")
        guard
            let url = try? URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale),
            !stale, url.startAccessingSecurityScopedResource()
        else { throw error }
        do {
            guard try CloudRelocation.directoryID(url) == identity else { throw error }
            try Self.check(url)
            return url
        } catch {
            url.stopAccessingSecurityScopedResource()
            throw error
        }
    }
}

/// Keys are private to this profile and installation. Neither a bookmark nor
/// the Keychain account enters the archive. Background reads cannot prompt.
enum BackupKeychain {
    private static let unavailable = ContentError("钥匙串", "无法读取或保存备份口令。请解锁钥匙串后重试，或在设置中重新指定口令。")

    private static func attributes(_ id: UUID) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "ReviewPlan") + ".Backup.v1."
                + LibraryLocation.profile,
            kSecAttrAccount as String: id.uuidString,
            kSecAttrSynchronizable as String: false,
            kSecUseAuthenticationContext as String: context,
        ]
    }

    static func read(_ id: UUID) throws -> String {
        var lookup = attributes(id)
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data, (1...4096).contains(data.count),
            let password = String(data: data, encoding: .utf8)
        else { throw unavailable }
        return password
    }

    static func save(_ password: String, id: UUID) throws {
        var item = attributes(id)
        item[kSecAttrLabel as String] = "ReviewPlan · 自动备份"
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw unavailable }
    }

    static func remove(_ id: UUID) throws {
        let status = SecItemDelete(attributes(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw unavailable }
    }
}

enum BackupPanel {
    static let validateBoard: @Sendable (Data) throws -> Void = { data in
        _ = try JSONDecoder().decode(CanvasLayout.self, from: data)
    }

    @MainActor static func choose() -> (url: URL, password: String?)? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.prompt = "检查备份"
        panel.message = "选择完整私人备份文件夹或加密的 .reviewbackup 文件。检查不会替换资料。"
        guard panel.runModal() == .OK, let source = panel.url else { return nil }
        if (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return (source, nil)
        }
        guard let password = password(creating: false) else { return nil }
        return (source, password)
    }

    @MainActor static func password(creating: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = creating ? "设置备份口令" : "解锁加密备份"
        alert.informativeText =
            creating
            ? "至少输入 8 个字符。请另行保管口令，遗失后无法恢复。此次手动备份不在钥匙串保存口令。"
            : "请输入制作这份备份时使用的口令。"
        let first = NSSecureTextField(frame: NSRect(x: 0, y: creating ? 32 : 0, width: 300, height: 24))
        first.placeholderString = "备份口令"
        first.setAccessibilityLabel("备份口令")
        let second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        second.placeholderString = "再次输入口令"
        second.setAccessibilityLabel("再次输入口令")
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: creating ? 56 : 24))
        fields.addSubview(first)
        if creating {
            fields.addSubview(second)
            first.nextKeyView = second
        }
        alert.accessoryView = fields
        alert.addButton(withTitle: creating ? "加密备份" : "解锁")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = first
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let password = first.stringValue
        guard (1...4096).contains(password.utf8.count),
            !creating || (password.count >= 8 && password == second.stringValue)
        else {
            let issue = NSAlert()
            issue.messageText = creating ? "请使用至少 8 个字符，并确保两次口令一致。" : "请输入有效的备份口令。"
            issue.runModal()
            return nil
        }
        return password
    }
}

import Foundation

public struct ContentError: LocalizedError, Equatable, Sendable {
    public let path: String
    public let reason: String

    public init(_ path: String, _ reason: String) {
        self.path = path
        self.reason = reason
    }

    public var errorDescription: String? { path.isEmpty ? reason : "\(path) — \(reason)" }
}

public struct Header: Codable, Sendable, Equatable {
    public let id: UUID
    public let version: Int
    public let title: String?
    public let order: Int?
    public let kind: String?
    public let source: String?

    /// Read unknown older values defensively. Existing headers are always edited
    /// in their original JSON representation, never reconstructed from this view.
    private struct DeclaredTime: Codable, Equatable, Sendable {
        let text: String?
        init(_ text: String) { self.text = text }
        init(from decoder: Decoder) throws { text = try? decoder.singleValueContainer().decode(String.self) }
        func encode(to encoder: Encoder) throws {
            guard let text else { throw ContentError("eventTime", "不能改写未知格式的日期") }
            var value = encoder.singleValueContainer()
            try value.encode(text)
        }
    }
    private let declaredTime: DeclaredTime?
    public var eventTime: String? { declaredTime.map { $0.text ?? "" } }
    private enum CodingKeys: String, CodingKey {
        case id, version, title, order, kind, source
        case declaredTime = "eventTime"
    }

    public init(
        id: UUID = UUID(), version: Int = 1, title: String? = nil, order: Int? = nil,
        kind: String? = nil, source: String? = nil, eventTime: String? = nil
    ) {
        self.id = id
        self.version = version
        self.title = title
        self.order = order
        self.kind = kind
        self.source = source
        self.declaredTime = eventTime.map(DeclaredTime.init)
    }

    public var isReadOnly: Bool {
        version > 1 || !Self.knownKinds.contains(kind ?? "text")
    }

    public static let knownKinds: Set<String> = [
        "text", "vocabulary", "example", "definition", "exercise", "review", "notes", "attachment",
    ]

    public static func read(_ data: Data, at path: String) throws -> Self {
        do {
            let header = try JSONDecoder().decode(Header.self, from: data)
            guard header.version >= 0 else { throw ContentError(path, "版本号无效") }
            if let title = header.title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ContentError(path, "标题不可为空")
            }
            return header
        } catch let error as ContentError { throw error } catch {
            throw ContentError(path, "元数据错误。请核对 JSON、UUID 与版本号。")
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Small studies keep their ordinary strings. A large catalog can retain
/// validated UTF-8 pages instead of duplicating the entire source, each
/// individual block and a second copy of every block in the search index.
enum StudyText: Sendable, Equatable {
    case inline(String)
    case document(Data, NSRange?)

    var value: String {
        switch self {
        case .inline(let value): return value
        case .document(let bytes, let range):
            let source = String(decoding: bytes, as: UTF8.self)
            guard let range else { return source }
            return (source as NSString).substring(with: range)
        }
    }
    var paged: Bool {
        if case .document = self { return true }
        return false
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.inline(let a), .inline(let b)): return a.utf8.elementsEqual(b.utf8)
        case (.document(let a, let x), .document(let b, let y)) where a == b && x == y: return true
        default: return lhs.value.utf8.elementsEqual(rhs.value.utf8)
        }
    }
}

public struct StudyBlock: Identifiable, Sendable, Equatable {
    public let id: UUID
    var storage: StudyText
    public var text: String { storage.value }
    init(id: UUID, text: String, attachments: [String], line: Int, range: NSRange) {
        self.id = id
        self.storage = .inline(text)
        self.attachments = attachments
        self.line = line
        self.range = range
    }
    public let attachments: [String]
    public let line: Int
    let range: NSRange

    public var summary: String {
        let preview = String(text.prefix(480))
        return preview.replacingOccurrences(
            of: #"!?\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression
        )
        .replacingOccurrences(of: #"(?m)^#{1,6}\s+|\*\*|__"#, with: "", options: .regularExpression)
        .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

public struct StudyModule: Identifiable, Sendable, Equatable {
    public let path: String
    public let header: Header
    private var contents: StudyText
    public var source: String { contents.value }
    public private(set) var blocks: [StudyBlock]

    init(path: String, header: Header, source: String, blocks: [StudyBlock]) {
        self.path = path
        self.header = header
        self.contents = .inline(source)
        self.blocks = blocks
    }

    package func holdingPage(_ bytes: Data) -> Self {
        var copy = self
        copy.contents = .document(bytes, nil)
        for index in copy.blocks.indices {
            copy.blocks[index].storage = .document(bytes, copy.blocks[index].range)
        }
        return copy
    }

    func matches(_ bytes: Data) -> Bool {
        switch contents {
        case .inline(let source): return source.utf8.elementsEqual(bytes)
        case .document(let page, _): return page == bytes
        }
    }
    public var id: UUID { header.id }
    public var title: String {
        header.title ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Edit a single body without serializing any marker, unknown field, or neighboring block.
    public func replacing(_ id: UUID, with text: String) throws -> Self {
        guard !header.isReadOnly, let block = blocks.first(where: { $0.id == id }) else {
            throw ContentError(path, "模块只读或内容块已移除。请先刷新。")
        }
        if text.utf8.elementsEqual(block.text.utf8) { return self }
        // Trailing line breaks delimit the next marker. Keep the editor draft
        // untouched while avoiding extra separators on each autosave.
        let normalized = String(text.dropLast(text.reversed().prefix { $0.isNewline }.count))
        let edited = (source as NSString).replacingCharacters(in: block.range, with: normalized)
        let next = try Markdown.parse(edited, at: path)
        guard next.blocks.map(\.id) == blocks.map(\.id), next.header == header else {
            throw ContentError(path, "正文修改影响了身份标记。请保留原标记。")
        }
        return next
    }
}

public struct Folder: Identifiable, Sendable, Equatable {
    public let header: Header
    public let path: String
    public var title: String { header.title ?? (path as NSString).lastPathComponent }
    public var id: UUID { header.id }
}

public struct Lesson: Identifiable, Sendable, Equatable {
    public let course: Folder
    public let unit: Folder
    public let folder: Folder
    public let modules: [StudyModule]
    public let attachments: [String]
    public var id: UUID { folder.id }
    public var title: String { folder.title }
    public var path: String { folder.path }
    public var isInbox: Bool { course.header.id == Catalog.inboxID }
    public var blocks: [StudyBlock] { modules.flatMap(\.blocks) }
    public func module(for block: UUID) -> StudyModule? {
        modules.first { $0.blocks.contains { $0.id == block } }
    }
}

/// Paths in public packages use "/" on every platform. Never resolve paths from markup as arbitrary URLs.
public enum ContentPath {
    public static let metadata = "review.json"
    public static let maxText = 8 * 1024 * 1024
    public static let maxFile = 128 * 1024 * 1024
    public static let maxTotal = 1024 * 1024 * 1024
    public static let maxFiles = 100_000
    public static let attachmentTypes: Set<String> = [
        "pdf", "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "gif", "webp", "txt", "md", "m4a", "mp3", "wav",
        "aac", "caf",
    ]

    public static func ignored(_ name: String) -> Bool {
        name.hasPrefix(".")
            || [
                "agents.md", "readme.md", "format.md", "格式说明.md", "内容格式.md", "license",
                "deriveddata", "node_modules", "__macosx", "thumbs.db",
            ].contains(name.lowercased()) || name.hasSuffix("~")
    }

    public static func validate(_ path: String, internalPath: Bool = false) throws {
        let parts = path.components(separatedBy: "/")
        guard parts.count <= (internalPath ? 22 : 12), path.utf8.count <= (internalPath ? 1536 : 960),
            !path.contains("\\"), !path.contains(":"), !path.contains("%"),
            path.rangeOfCharacter(from: .controlCharacters) == nil,
            parts.allSatisfy({
                !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255
                    && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && !$0.hasSuffix(".")
            })
        else { throw ContentError(path, "路径越界或包含不安全的字符") }
    }

    public static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.folding(
            options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    public static func validateFiles(
        _ files: [String: Data], archive: Bool = false, logicalAttachments: Set<String> = []
    ) throws {
        guard files.count + logicalAttachments.count <= (archive ? 3 * maxFiles : maxFiles) else {
            throw ContentError("", "文件太多，请分批导入")
        }
        var nodes = [String: (name: String, file: Bool)]()
        var total = 0
        for path in Array(files.keys) + Array(logicalAttachments) {
            try validate(path, internalPath: archive)
            let parts = path.components(separatedBy: "/")
            var prefix = ""
            for (index, part) in parts.enumerated() {
                prefix += (index == 0 ? "" : "/") + part
                let identifier = key(prefix)
                let file = index == parts.count - 1
                if let existing = nodes[identifier] {
                    guard !file, !existing.file, existing.name.utf8.elementsEqual(prefix.utf8) else {
                        throw ContentError(path, "文件和目录重名或路径规范化后冲突")
                    }
                } else {
                    nodes[identifier] = (prefix, file)
                }
            }
            guard let bytes = files[path] else {
                let ext = (path as NSString).pathExtension.lowercased()
                guard !archive, parts.count >= 5, parts[3] == "附件",
                    !parts.contains(where: ContentPath.ignored), attachmentTypes.contains(ext)
                else { throw ContentError(path, "远端附件不符合课次的文件规范") }
                continue
            }
            total += bytes.count
            let ext = (path as NSString).pathExtension.lowercased()
            let limit = !archive && ["md", "json", "txt"].contains(ext) ? maxText : maxFile
            guard !bytes.isEmpty, bytes.count <= limit, total <= (archive ? 3 * maxTotal : maxTotal) else {
                throw ContentError(path, "文件为空、未写完或超过资料大小限制")
            }
        }
    }

    public static func relativeAttachment(_ link: String, module: String) throws -> String {
        guard let decoded = link.removingPercentEncoding, decoded.hasPrefix("附件/") else {
            throw ContentError(module, "仅支持同课次的相对附件链接「\(link)」")
        }
        try validate(decoded)
        return (module as NSString).deletingLastPathComponent + "/" + decoded
    }
}

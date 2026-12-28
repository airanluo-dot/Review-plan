import Foundation

#if os(macOS)
import CoreGraphics
import ImageIO
#endif

/// A fully validated snapshot. All mutations go through the same constructor before commit.
public struct Catalog: Sendable {
    public static let inboxID = UUID(uuidString: "603DDD1E-73AE-46DD-A1A6-0DA5D37CCE60")!
    public static let unfiledID = UUID(uuidString: "A1AD4EE9-05F5-47E1-B700-817C3CBC461A")!
    public let courses: [Folder]
    public let units: [Folder]
    public private(set) var lessons: [Lesson]
    public let identities: [UUID: String]
    public let roles: [UUID: String]
    public let filesByIdentity: [String: String]
    public let readOnly: Bool
    public private(set) var parsedCount: Int
    private let paged: Bool
    /// Declarations from the open content format only. System stamps and
    /// personal overrides are kept out of the catalog and resolved by StudyStore.
    public let declaredTimes: [UUID: Date]
    public let timeWarnings: [String]

    /// Only the asset provider may attest to an original that is not resident.
    /// A Markdown link alone never authorizes a path, even in online mode.
    public init(
        files: [String: Data], previous: Catalog? = nil, logicalAttachments: Set<String> = []
    ) throws {
        try self.init(
            files: files, previous: previous, logicalAttachments: logicalAttachments, verifiedModules: [:])
    }

    /// Store has already parsed these immutable pages with Markdown.parse
    /// after verifying their content addresses. All cross-file checks below
    /// still run, including dependency edges and role uniqueness.
    package init(
        files: [String: Data], previous: Catalog?, logicalAttachments: Set<String>,
        verifiedModules: [String: StudyModule]
    ) throws {
        try ContentPath.validateFiles(files, logicalAttachments: logicalAttachments)
        let paged = files.values.reduce(0) { $0 + $1.count } > 24 << 20
        self.paged = paged
        var dates = [UUID: Date]()
        var timeIssues = [String]()
        func readTime(_ header: Header, at path: String, allowed: Bool) {
            guard let raw = header.eventTime else { return }
            if !allowed {
                timeIssues.append("\(path) — eventTime 只用于课次和模块。已保留原文。")
            } else if let date = EventClock.parse(raw) {
                dates[header.id] = date
            } else {
                timeIssues.append("\(path) — eventTime 无法识别。请提供带时区的日期时间或公历日期。已保留原文，时间线使用下一级时间来源。")
            }
        }
        var seen = [UUID: String]()
        var roles = [UUID: String]()
        var records = [String: String]()
        var folders = [String: Folder]()
        var docs = [String: [StudyModule]]()
        var assets = [String: [String]]()
        var cache = [String: StudyModule]()
        var count = 0
        var readOnly = false
        if let previous {
            for lesson in previous.lessons {
                for module in lesson.modules { cache[module.path] = module }
            }
        }
        func register(_ id: UUID, path: String) throws {
            if let other = seen[id] {
                throw ContentError(path, "UUID \(id) 与 \(other) 重复。请核对原件，复制品须使用新 UUID。")
            }
            seen[id] = path
        }
        for (path, bytes) in files {
            try Task.checkCancellation()
            let parts = path.components(separatedBy: "/")
            guard !parts.contains(where: ContentPath.ignored) else {
                throw ContentError(path, "规则、隐藏文件与生成物不能作为学习内容")
            }
            let parent = (path as NSString).deletingLastPathComponent
            if (2...4).contains(parts.count), parts.last == ContentPath.metadata {
                let header = try Header.read(bytes, at: path)
                try register(header.id, path: path)
                readTime(header, at: path, allowed: parts.count == 4)
                roles[header.id] = "folder-\(parts.count - 1)"
                folders[parent] = Folder(header: header, path: parent)
                records["folder:\(header.id)"] = path
                if header.isReadOnly { readOnly = true }
            } else if parts.count == 4, path.lowercased().hasSuffix(".md") {
                let module: StudyModule
                if let verified = verifiedModules[path], verified.path.utf8.elementsEqual(path.utf8) {
                    module = verified
                    if cache[path] == nil { count += 1 }
                } else if let known = cache[path], known.path.utf8.elementsEqual(path.utf8),
                    known.matches(bytes)
                {
                    module = known
                } else {
                    let parsed = try Self.parseModule(bytes, at: path)
                    module = paged ? parsed.holdingPage(bytes) : parsed
                    count += 1
                }
                try register(module.id, path: path)
                readTime(module.header, at: path, allowed: true)
                roles[module.id] = "module"
                records["module:\(module.id)"] = path
                for block in module.blocks {
                    try register(block.id, path: path)
                    roles[block.id] = "block"
                    for link in block.attachments where files[link] == nil && !logicalAttachments.contains(link) {
                        throw ContentError(path, "缺少附件「\(link)」")
                    }
                }
                docs[parent, default: []].append(module)
                if module.header.version > 1 { readOnly = true }
            } else if parts.count >= 5, parts[3] == "附件" {
                try Self.validateAttachment(bytes, at: path)
                assets[parts.prefix(3).joined(separator: "/"), default: []].append(path)
            } else {
                throw ContentError(path, "未知文件或目录层级。请核对资料规范，散件请直接导入。")
            }
        }
        for path in logicalAttachments {
            assets[path.split(separator: "/").prefix(3).joined(separator: "/"), default: []].append(path)
        }
        for path in Set(docs.keys).union(assets.keys) where folders[path] == nil {
            throw ContentError(path, "缺少课次 review.json")
        }
        var courses = [Folder]()
        var units = [Folder]()
        var lessons = [Lesson]()
        for (path, folder) in folders {
            let parts = path.components(separatedBy: "/")
            guard let course = folders[parts[0]] else { throw ContentError(path, "缺少课程 review.json") }
            switch parts.count {
            case 1: courses.append(folder)
            case 2: units.append(folder)
            default:
                guard let unit = folders[(path as NSString).deletingLastPathComponent] else {
                    throw ContentError(path, "缺少单元 review.json")
                }
                let modules = docs[path, default: []].sorted {
                    Self.precedes($0.header, $0.path, $1.header, $1.path)
                }
                let attachments = assets[path, default: []].sorted()
                for asset in attachments {
                    records["asset:\(folder.id)/\(asset.dropFirst(path.count + 1))"] = asset
                }
                lessons.append(
                    Lesson(course: course, unit: unit, folder: folder, modules: modules, attachments: attachments))
            }
        }
        func ordered(_ a: Folder, _ b: Folder) -> Bool { Self.precedes(a.header, a.path, b.header, b.path) }
        self.courses = courses.sorted(by: ordered)
        self.units = units.sorted(by: ordered)
        self.lessons = lessons.sorted {
            if $0.course.id != $1.course.id { return ordered($0.course, $1.course) }
            if $0.unit.id != $1.unit.id { return ordered($0.unit, $1.unit) }
            return ordered($0.folder, $1.folder)
        }
        if let previous {
            for (id, role) in roles where previous.roles[id] != nil && previous.roles[id] != role {
                throw ContentError(seen[id] ?? "", "已有 UUID 被用于不同层级，已停止以保护原记录。")
            }
        }
        self.roles = roles
        identities = seen
        filesByIdentity = records
        self.readOnly = readOnly
        parsedCount = count
        declaredTimes = dates
        timeWarnings = timeIssues.sorted()
    }

    private static func parseModule(_ bytes: Data, at path: String) throws -> StudyModule {
        guard let source = String(data: bytes, encoding: .utf8) else {
            throw ContentError(path, "需要 UTF-8 Markdown")
        }
        return try Markdown.parse(source, at: path)
    }

    /// A content-only update is equivalent to rebuilding if all metadata,
    /// identities, order and dependency edges remain identical. The file layer
    /// has already proved that no managed path or non-document changed.
    /// Any structural difference falls back to the complete constructor.
    package func refreshingBodies(_ changes: [String: Data]) throws -> (catalog: Catalog, edits: [StudyBlock])? {
        var copy = self
        copy.parsedCount = 0
        var pending = changes
        var edits = [StudyBlock]()
        for (i, lesson) in lessons.enumerated() {
            if pending.isEmpty { break }
            try Task.checkCancellation()
            var updated: [StudyModule]?
            for (j, original) in lesson.modules.enumerated() {
                guard let bytes = pending.removeValue(forKey: original.path) else { continue }
                let parsed = try Self.parseModule(bytes, at: original.path)
                let fresh = paged ? parsed.holdingPage(bytes) : parsed
                // Header spelling and unknown keys are part of the document too.
                // A canonically equivalent rename must refresh the search title.
                let before = original.source.utf8.prefix(while: { $0 != 10 && $0 != 13 })
                let after = fresh.source.utf8.prefix(while: { $0 != 10 && $0 != 13 })
                guard original.header == fresh.header, before.elementsEqual(after),
                    original.blocks.count == fresh.blocks.count
                else {
                    return nil
                }
                for (old, new) in zip(original.blocks, fresh.blocks) {
                    guard old.id == new.id, old.attachments == new.attachments else { return nil }
                    if !old.text.utf8.elementsEqual(new.text.utf8) { edits.append(new) }
                }
                if updated == nil { updated = lesson.modules }
                updated?[j] = fresh
                copy.parsedCount += 1
            }
            if let updated {
                copy.lessons[i] = Lesson(
                    course: lesson.course, unit: lesson.unit, folder: lesson.folder,
                    modules: updated, attachments: lesson.attachments)
            }
        }
        guard pending.isEmpty else { return nil }
        return (copy, edits)
    }

    public func units(in course: Folder) -> [Folder] {
        units.filter { ($0.path as NSString).deletingLastPathComponent == course.path }
    }

    private static func precedes(_ a: Header, _ aPath: String, _ b: Header, _ bPath: String) -> Bool {
        let left = a.order ?? Int.max
        let right = b.order ?? Int.max
        if left != right { return left < right }
        return aPath.localizedStandardCompare(bPath) == .orderedAscending
    }

    public static func validateAttachment(_ data: Data, at path: String) throws {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ContentPath.attachmentTypes.contains(ext) else { throw ContentError(path, "不支持这种附件类型") }
        let valid: Bool
        switch ext {
        case "pdf":
            valid =
                data.starts(with: "%PDF-".utf8)
                && data.suffix(4096).range(of: Data("%%EOF".utf8)) != nil
                && data.suffix(4096).range(of: Data("startxref".utf8)) != nil
        case "jpg", "jpeg":
            valid = data.starts(with: [0xff, 0xd8, 0xff]) && data.suffix(2).elementsEqual([0xff, 0xd9])
        case "png":
            valid =
                data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
                && data.suffix(12).range(of: Data("IEND".utf8)) != nil
        case "txt", "md": valid = String(data: data, encoding: .utf8) != nil && !data.contains(0)
        case "gif": valid = data.starts(with: "GIF8".utf8)
        case "webp": valid = data.dropFirst(8).starts(with: "WEBP".utf8)
        case "heic", "heif", "m4a": valid = data.dropFirst(4).starts(with: "ftyp".utf8)
        case "tiff", "tif":
            valid = data.starts(with: [0x49, 0x49, 0x2A, 0]) || data.starts(with: [0x4D, 0x4D, 0, 0x2A])
        case "wav": valid = data.starts(with: "RIFF".utf8) && data.dropFirst(8).starts(with: "WAVE".utf8)
        case "caf": valid = data.starts(with: "caff".utf8)
        default: valid = !data.isEmpty
        }
        guard valid else { throw ContentError(path, "附件损坏或格式与扩展名不符") }
        #if os(macOS)
        // Preflight container structure without rasterizing high-resolution originals.
        if ext == "pdf" {
            guard let provider = CGDataProvider(data: data as CFData),
                let document = CGPDFDocument(provider),
                document.isEncrypted || document.numberOfPages > 0
            else {
                throw ContentError(path, "无法读取 PDF 文档结构，请检查原件")
            }
        } else if ["png", "jpeg", "jpg", "tiff", "tif", "gif", "heif", "heic", "webp"].contains(ext) {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let image = CGImageSourceCreateWithData(data as CFData, options),
                CGImageSourceGetCount(image) > 0,
                let fields = CGImageSourceCopyPropertiesAtIndex(image, 0, options) as? [CFString: Any],
                let width = (fields[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                let height = (fields[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                (1...65536).contains(width), (1...65536).contains(height), width * height <= 268435456
            else {
                throw ContentError(path, "图片结构损坏或像素总数过大")
            }
        }
        #endif
    }
}

import Foundation
import StudyCore

/// Display names are never resolved as paths. A UUID identifies a particular
/// immutable original and the recorded digest verifies its bytes on use.
public struct LearningMedia: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let byteCount: Int64
    public let sha256: String
    public let fileExtension: String

    static let directory = "private/learning/media/"
    public static let audioTypes: Set<String> = [
        "wav", "m4a", "mp3", "caf", "aac", "aif", "aiff", "flac", "mp4",
    ]
    public static let documentTypes: Set<String> = [
        "pdf", "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif",
        "docx", "csv", "txt", "md", "markdown", "json", "vtt", "srt", "tsv",
    ]

    public var isAudio: Bool { Self.audioTypes.contains(fileExtension) }
    var path: String { Self.directory + id.uuidString.lowercased() + "." + fileExtension }

    static func validPath(_ path: String) -> Bool {
        guard path.hasPrefix(directory) else { return false }
        let parts = path.dropFirst(directory.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])),
            id.uuidString.lowercased() == parts[0]
        else { return false }
        let ext = String(parts[1])
        return audioTypes.contains(ext) || documentTypes.contains(ext)
    }

    func check() throws {
        guard Self.validPath(path), VaultWire.sha256(sha256), !name.isEmpty, name.utf8.count <= 1024,
            !name.contains("/"), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            byteCount > 0, byteCount <= Int64(DiskFile.maximum)
        else { throw ContentError("私人原件", "文件类型、编号、名称或长度无效。已保留原件。") }
    }

    func verify(_ file: DiskFile) throws {
        try check()
        guard file.sha256 == sha256, file.size == byteCount else {
            throw ContentError("私人原件", "原件已替换或不完整，请检查备份。")
        }
    }
}

public struct LearningMediaImport: Sendable {
    public let media: LearningMedia
    let file: DiskFile
    let access: ImportSelection
    var reader: AssetReaderLease? = nil

    public static func prepare(_ url: URL) throws -> Self {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil else {
            throw ContentError("课堂资料", "请选择这台 Mac 上的文件。")
        }
        let access = ImportSelection([url])
        let ext = url.pathExtension.lowercased()
        guard LearningMedia.audioTypes.contains(ext) || LearningMedia.documentTypes.contains(ext) else {
            throw ContentError("原件", "这种文件暂不能存入私人学习记录。")
        }
        let file = try DiskFile(url)
        let media = LearningMedia(
            id: UUID(), name: url.lastPathComponent, byteCount: file.size, sha256: file.sha256, fileExtension: ext)
        try media.check()
        // The private text decoder also accepts a UTF-16 BOM. The course
        // format remains UTF-8 only and is not modified by this private import.
        if ContentPath.attachmentTypes.contains(ext), !["txt", "md"].contains(ext) {
            try file.validateAttachment(path: media.path)
        }
        return Self(media: media, file: file, access: access)
    }

    /// A parser reads the granted URL, then verifies this stamp again before
    /// accepting extracted text. The journal also verifies the digest on copy.
    public func verifySource() throws {
        guard try Stamp.inspect(file.url) == file.stamp else { throw SyncIssue.changed }
    }
}

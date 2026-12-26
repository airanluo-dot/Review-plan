import AVFoundation
import Darwin
import Foundation
import ImageIO
import PDFKit
import StudyCore

/// The worker constructs a fresh object, finishes, and transfers sole ownership to the sheet.
/// No PDFDocument or AVAudioPlayer is shared with the index or the canvas.
enum PreparedAttachment: @unchecked Sendable {
    case pdf(PDFDocument)
    case image(CGImage, originalSide: Int)
    case text(String)
    case audio(AVAudioPlayer)

    static func load(_ url: URL) async throws -> Self {
        let worker = Task.detached(priority: .userInitiated) { try read(url) }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            worker.cancel()
        }
    }

    private static func read(_ url: URL) throws -> Self {
        try Task.checkCancellation()
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil else {
            throw AttachmentError.localOnly
        }
        let ext = url.pathExtension.lowercased()
        let limit = ["md", "txt"].contains(ext) ? ContentPath.maxText : ContentPath.maxFile
        let data = try bytes(at: url, limit: limit)
        try Catalog.validateAttachment(data, at: url.lastPathComponent)
        try Task.checkCancellation()
        switch ext {
        case "pdf":
            guard let document = PDFDocument(data: data) else { throw AttachmentError.invalid }
            guard !document.isLocked else { throw AttachmentError.locked }
            guard document.pageCount > 0 else { throw AttachmentError.invalid }
            return .pdf(document)
        case "txt", "md":
            guard let text = String(data: data, encoding: .utf8) else { throw AttachmentError.invalid }
            return .text(text)
        case "m4a", "mp3", "wav", "aac", "caf":
            // A local, in-memory audio source cannot be a streaming playlist.
            guard let player = try? AVAudioPlayer(data: data), player.duration.isFinite, player.duration > 0 else {
                throw AttachmentError.invalid
            }
            return .audio(player)
        default:
            return try image(from: data)
        }
    }

    private static func bytes(at url: URL, limit: Int) throws -> Data {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard fd >= 0 else { throw AttachmentError.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            before.st_size > 0, before.st_size <= limit
        else { throw AttachmentError.invalid }

        var data = Data()
        data.reserveCapacity(Int(before.st_size))
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= limit - data.count else { throw AttachmentError.invalid }
            data.append(chunk)
        }
        var after = stat()
        guard fstat(fd, &after) == 0, before.st_size == data.count, after.st_size == before.st_size,
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        else { throw AttachmentError.changed }
        return data
    }

    private static func image(from data: Data) throws -> Self {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
            let fields = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (fields[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (fields[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            (1...65_536).contains(width), (1...65_536).contains(height), width * height <= 268_435_456
        else { throw AttachmentError.invalid }

        // Decode at native resolution up to 16 MP / 8192 px. Large sources never become
        // full-sized NSImages just to display the preview. Image I/O applies EXIF rotation.
        let side = max(width, height)
        let ratio = min(1, sqrt(16_777_216.0 / Double(width * height)))
        let maximum = max(1, min(8192, Int(Double(side) * ratio)))
        let settings: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximum,
        ]
        try Task.checkCancellation()
        guard let result = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary) else {
            throw AttachmentError.invalid
        }
        return .image(result, originalSide: side)
    }
}

enum AttachmentError: String, LocalizedError {
    case localOnly = "只允许预览资料库内的本地附件。"
    case unavailable = "文件已移动或读取权限失效。请重新授权资料库并扫描。"
    case invalid = "文件为空、过大或无法解码。请核对原件格式和大小。"
    case locked = "讲义有密码保护。请先在“预览”中解锁一个副本，再导入。"
    case changed = "文件仍在写入。请等待写入完成后重试。"

    var errorDescription: String? { rawValue }
}

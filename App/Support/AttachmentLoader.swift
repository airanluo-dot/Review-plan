import AVFoundation
import Darwin
import Foundation
import ImageIO
import PDFKit
import StudyCore
import UniformTypeIdentifiers

/// Each component is opened relative to the library or preview directory
/// selected by the caller. Only this read-only descriptor reaches a decoder.
/// No document link can select a second pathname or replace the open file.
final class PreviewOriginal: @unchecked Sendable {
    let descriptor: Int32
    let length: Int64
    let ext: String
    private let initial: stat
    var readURL: URL { URL(fileURLWithPath: "/dev/fd/\(descriptor)") }

    init(_ url: URL, under root: URL) throws {
        for candidate in [root, url] {
            guard candidate.isFileURL, (candidate.host ?? "").isEmpty,
                candidate.user == nil, candidate.password == nil, candidate.port == nil,
                candidate.query == nil, candidate.fragment == nil
            else { throw AttachmentError.localOnly }
        }
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard url.path.utf8.starts(with: base.utf8) else { throw AttachmentError.localOnly }
        let relative = String(decoding: url.path.utf8.dropFirst(base.utf8.count), as: UTF8.self)
        try ContentPath.validate(relative)
        ext = url.pathExtension.lowercased()
        let parts = relative.components(separatedBy: "/")
        guard !parts.contains(where: ContentPath.ignored), ContentPath.attachmentTypes.contains(ext),
            let file = parts.last
        else { throw AttachmentError.localOnly }
        let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var directory = open(root.path, directoryFlags)
        guard directory >= 0 else { throw AttachmentError.localOnly }
        defer { close(directory) }
        for part in parts.dropLast() {
            let child = openat(directory, part, directoryFlags)
            guard child >= 0 else { throw AttachmentError.localOnly }
            close(directory)
            directory = child
        }
        let fd = openat(directory, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw AttachmentError.localOnly }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_size > 0, info.st_size <= 5 << 30
        else {
            close(fd)
            throw AttachmentError.invalid
        }
        descriptor = fd
        length = info.st_size
        initial = info
    }

    deinit { close(descriptor) }

    func validate() throws {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_ino == initial.st_ino,
            info.st_dev == initial.st_dev, info.st_size == length,
            info.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec,
            info.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
            info.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec,
            info.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec
        else { throw AttachmentError.changed }
    }

    func bytes(at offset: Int64 = 0, count: Int) throws -> Data {
        guard offset >= 0, offset <= length, (0...ContentPath.maxText).contains(count) else {
            throw AttachmentError.invalid
        }
        try validate()
        let total = min(Int(length - offset), count)
        var data = Data(count: total)
        try data.withUnsafeMutableBytes { buffer in
            var done = 0
            while done < total {
                try Task.checkCancellation()
                let result = pread(
                    descriptor, buffer.baseAddress!.advanced(by: done), total - done, offset + Int64(done))
                if result < 0, errno == EINTR { continue }
                guard result > 0 else { throw AttachmentError.invalid }
                done += result
            }
        }
        try validate()
        return data
    }

    // Keep giant transcripts navigable without building an entire attributed
    // string. A UTF-8 scalar crossing the boundary belongs to the earlier page.
    static let pageSize = 256 << 10
    var pageCount: Int { (Int(length) + Self.pageSize - 1) / Self.pageSize }

    func text(on page: Int) throws -> String {
        guard (1...pageCount).contains(page) else { throw AttachmentError.invalid }
        let start = Int64(page - 1) * Int64(Self.pageSize)
        let chunk = try bytes(at: start, count: Self.pageSize + 3)
        var lower = 0
        var upper = min(chunk.count, Self.pageSize)
        if page > 1 {
            while lower < min(3, chunk.count), chunk[lower] & 0xc0 == 0x80 { lower += 1 }
        }
        while upper < chunk.count, chunk[upper] & 0xc0 == 0x80 { upper += 1 }
        guard lower <= upper, !chunk[lower..<upper].contains(0),
            let value = String(data: chunk[lower..<upper], encoding: .utf8)
        else { throw AttachmentError.invalid }
        return value
    }
}

/// Native objects are constructed off the main actor. A sheet retains the
/// descriptor for the lifetime of a lazy PDF or audio reader.
enum PreparedAttachment: @unchecked Sendable {
    case pdf(PDFDocument, PreviewOriginal)
    case image(CGImage, originalSide: Int)
    case text(String)
    case pages(PreviewOriginal)
    case audio(AVAudioPlayer, PreviewOriginal)

    static func load(_ url: URL, under root: URL?) async throws -> Self {
        guard let root else { throw AttachmentError.localOnly }
        let worker = Task.detached(priority: .userInitiated) { try read(url, root: root) }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            worker.cancel()
        }
    }

    private static func read(_ url: URL, root: URL) throws -> Self {
        try Task.checkCancellation()
        let file = try PreviewOriginal(url, under: root)
        let signature = try file.bytes(count: 128)
        guard !signature.starts(with: "version https://git-lfs.github.com/spec/".utf8) else {
            throw AttachmentError.pointer
        }
        let preview: Self
        switch file.ext {
        case "pdf":
            guard signature.starts(with: "%PDF-".utf8), let document = PDFDocument(url: file.readURL) else {
                throw AttachmentError.invalid
            }
            guard !document.isLocked else { throw AttachmentError.locked }
            guard document.pageCount > 0 else { throw AttachmentError.invalid }
            preview = .pdf(document, file)
        case "txt", "md":
            if file.length > ContentPath.maxText {
                _ = try file.text(on: 1)
                preview = .pages(file)
            } else {
                let data = try file.bytes(count: Int(file.length))
                guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                    throw AttachmentError.invalid
                }
                preview = .text(text)
            }
        case "m4a", "mp3", "wav", "aac", "caf":
            let hint = try audioType(file.ext, signature: signature)
            guard let player = try? AVAudioPlayer(contentsOf: file.readURL, fileTypeHint: hint.rawValue),
                player.duration.isFinite, player.duration > 0
            else { throw AttachmentError.invalid }
            preview = .audio(player, file)
        default:
            preview = try image(file)
        }
        try file.validate()
        return preview
    }

    private static func audioType(_ ext: String, signature: Data) throws -> AVFileType {
        let tagged = signature.starts(with: "ID3".utf8)
        let frame = signature.count >= 2 && signature[0] == 0xff && signature[1] & 0xe0 == 0xe0
        switch ext {
        case "wav" where signature.starts(with: "RIFF".utf8) && signature.dropFirst(8).starts(with: "WAVE".utf8):
            return .wav
        case "caf" where signature.starts(with: "caff".utf8): return .caf
        case "m4a" where signature.dropFirst(4).starts(with: "ftyp".utf8): return .m4a
        case "mp3" where frame || tagged: return .mp3
        case "aac" where frame || tagged || signature.starts(with: "ADIF".utf8): return .init("public.aac-audio")
        default: throw AttachmentError.invalid
        }
    }

    private static func image(_ file: PreviewOriginal) throws -> Self {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file.readURL as CFURL, options),
            let identifier = CGImageSourceGetType(source), let actual = UTType(identifier as String),
            let expected = UTType(filenameExtension: file.ext), actual.conforms(to: .image),
            actual.conforms(to: expected) || expected.conforms(to: actual),
            let fields = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (fields[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (fields[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            (1...65_536).contains(width), (1...65_536).contains(height), width * height <= 268_435_456
        else { throw AttachmentError.invalid }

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
    case invalid = "文件为空、过大或无法解码。请核对原件格式和大小。"
    case changed = "原件已修改，请重新打开。"
    case pointer = "此文件只有 Git LFS 指针。请先下载完整原件。"
    case locked = "讲义有密码保护。请先在“预览”中解锁一个副本，再导入。"

    var errorDescription: String? { rawValue }
}

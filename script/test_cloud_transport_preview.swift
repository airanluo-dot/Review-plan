import AVFoundation
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// Runs the app's real loader without a window or any personal library.
@main enum AttachmentProbe {
    enum Failure: Error { case mismatch }
    static func check(_ condition: Bool) throws {
        if !condition { throw Failure.mismatch }
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let folder = root.appendingPathComponent("preview")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let handout = folder.appendingPathComponent("讲义.pdf")
        let seed = URL(fileURLWithPath: "Examples/Starter/数学/复数/复数根/附件/讲义.pdf")
        try FileManager.default.copyItem(at: seed, to: handout)
        guard case .pdf(let document, let pin) = try await PreparedAttachment.load(handout, under: folder) else {
            throw Failure.mismatch
        }
        try withExtendedLifetime(pin) {
            try check(document.pageCount >= 2 && document.page(at: 1) != nil)
        }
        print("Local PDFKit from pinned descriptor: \(document.pageCount) pages")

        let wave = folder.appendingPathComponent("sample.wav")
        let length = (129 << 20) + 44
        var header = Data("RIFF".utf8)
        func add(_ value: Int) {
            var number = UInt32(value).littleEndian
            withUnsafeBytes(of: &number) { header.append(contentsOf: $0) }
        }
        add(length - 8)
        header.append(Data("WAVEfmt ".utf8))
        add(16); add(0x0001_0001); add(16000); add(32000); add(0x0010_0002)
        header.append(Data("data".utf8)); add(length - 44)
        try header.write(to: wave)
        let file = try FileHandle(forWritingTo: wave)
        try file.truncate(atOffset: UInt64(length))
        try file.close()
        guard case .audio(let audio, let audioPin) = try await PreparedAttachment.load(wave, under: folder) else {
            throw Failure.mismatch
        }
        try check(audioPin.length == length && audio.duration > 3600)
        print("Local AVAudioPlayer: \(audioPin.length) bytes, \(audio.duration) seconds; no playback started")

        let png = folder.appendingPathComponent("image.png")
        guard
            let canvas = CGContext(
                data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let image = canvas.makeImage(),
            let destination = CGImageDestinationCreateWithURL(
                png as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.mismatch }
        CGImageDestinationAddImage(destination, image, nil)
        try check(CGImageDestinationFinalize(destination))
        guard case .image(let thumbnail, let dimension) = try await PreparedAttachment.load(png, under: folder)
        else { throw Failure.mismatch }
        try check(dimension == 32 && thumbnail.width == 32)
        print("Image I/O thumbnail: \(thumbnail.width)x\(thumbnail.height)")

        let text = folder.appendingPathComponent("long.txt")
        try Data().write(to: text)
        let output = try FileHandle(forWritingTo: text)
        let block = Data(repeating: 65, count: PreviewOriginal.pageSize - 1) + Data("🧮".utf8)
        var sha = SHA256()
        for _ in 0...35 {
            try output.write(contentsOf: block)
            sha.update(data: block)
        }
        try output.close()
        guard case .pages(let pages) = try await PreparedAttachment.load(text, under: folder) else {
            throw Failure.mismatch
        }
        var result = SHA256()
        for number in 1...pages.pageCount {
            result.update(data: Data(try pages.text(on: number).utf8))
        }
        try check(result.finalize() == sha.finalize())
        print("Paged UTF-8: \(pages.length) bytes across \(pages.pageCount) pages, exact digest")
        try Data("changed".utf8).write(to: text)
        do { _ = try pages.text(on: 1); throw Failure.mismatch } catch AttachmentError.changed {}

        let outsider = root.appendingPathComponent("outside.txt")
        try Data("private fixture".utf8).write(to: outsider)
        let link = folder.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsider)
        let alias = folder.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let fake = folder.appendingPathComponent("external.mp3")
        try Data("#EXTM3U\nhttps://example.invalid/stream".utf8).write(to: fake)
        let pointer = folder.appendingPathComponent("file.txt")
        try Data("version https://git-lfs.github.com/spec/v1\n".utf8).write(to: pointer)
        for candidate in [
            outsider, link, alias.appendingPathComponent("outside.txt"), fake, pointer,
            URL(string: "https://example.invalid/external.txt")!,
        ] {
            do {
                _ = try await PreparedAttachment.load(candidate, under: folder)
                throw Failure.mismatch
            } catch is AttachmentError {}
        }
        print("Rejected out-of-root paths, links, changed originals, playlists, pointers and external URLs")
    }
}

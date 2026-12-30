#if os(macOS)
import AVFoundation
import CoreGraphics
import CoreML
import CoreMedia
import Foundation
import ImageIO
import PDFKit
import Speech
import StudyCore
import Vision

public enum NativeStudyImport {
    public typealias Progress = @Sendable (Int, Int) -> Void

    /// All decoders run on a worker. Each decoder sees only the selected
    /// original. Never request OCR for a PDF page with a usable text layer.
    public static func read(
        _ source: LearningMediaImport, progress: Progress = { _, _ in }
    ) throws -> ParsedStudyText {
        // Keep recognition native in the shipping application. The internal
        // entry point also lets integration tests exercise real rendered
        // pixels independently of an unavailable Vision runtime on a VM.
        try read(source, progress: progress) { image in
            do {
                return try recognize(image)
            } catch {
                try Task.checkCancellation()
                // A framework failure need not bridge to VNErrorDomain,
                // for example when Core ML cannot load its local resources.
                // This catch is limited to the actual recognition stage.
                if error is ContentError { throw error }
                let cause = error as NSError
                throw ContentError("文字识别", "本机文字识别暂不可用（\(cause.code)）。原件未改动，请稍后重试或导入已有的文字转录。")
            }
        }
    }

    static func read(
        _ source: LearningMediaImport, progress: Progress = { _, _ in },
        recognizeScan: (CGImage) throws -> String
    ) throws -> ParsedStudyText {
        let url = source.file.url
        try source.verifySource()
        let result: ParsedStudyText
        switch source.media.fileExtension {
        case "pdf": result = try pdf(url, progress: progress, recognizeScan: recognizeScan)
        case "jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "gif", "webp":
            result = try image(url, progress: progress, recognizeScan: recognizeScan)
        case let type where LearningMedia.audioTypes.contains(type):
            let recording = try AVAudioFile(forReading: url)
            guard recording.length > 0, recording.processingFormat.sampleRate.isFinite,
                recording.processingFormat.sampleRate > 0
            else {
                throw ContentError("录音", "音频为空或无法解码，请检查录音文件。")
            }
            result = .init(kind: .audio, passages: [])
        default: result = try StudyDocumentParser.parse(source)
        }
        try Task.checkCancellation()
        try source.verifySource()
        return result
    }

    private static func image(
        _ url: URL, progress: Progress, recognizeScan: (CGImage) throws -> String
    ) throws -> ParsedStudyText {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let images = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            throw ContentError("图片", "无法打开图片，请确认格式。")
        }
        let ext = url.pathExtension.lowercased()
        let count = ["tif", "tiff"].contains(ext) ? CGImageSourceGetCount(images) : 1
        guard (1...2500).contains(count) else { throw ContentError("图片", "请将多页图片拆分后重新导入。") }
        var collected = StudyPassageCollector()
        for i in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                let attributes: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 4096,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(images, i, attributes as CFDictionary) else {
                    throw ContentError("图片", "这一页无法解码。")
                }
                let text = try recognizeScan(image)
                if !text.isEmpty { try collected.append(.init(text: text, page: count > 1 ? i + 1 : nil)) }
            }
            progress(i + 1, count)
        }
        guard !collected.passages.isEmpty else { throw ContentError("图片", "未识别到文字。请尝试更清晰或更正的图片。") }
        return .init(kind: .picture, passages: collected.passages)
    }

    private static func pdf(
        _ url: URL, progress: Progress, recognizeScan: (CGImage) throws -> String
    ) throws -> ParsedStudyText {
        guard let document = PDFDocument(url: url), !document.isLocked,
            document.allowsCopying, (1...10_000).contains(document.pageCount)
        else { throw ContentError("PDF", "请确认文档允许复制、已解锁，且页数未超过一万页。") }
        var collected = StudyPassageCollector()
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            let text = try autoreleasepool { () throws -> String in
                guard let page = document.page(at: index) else {
                    throw ContentError("PDF", "无法读取第 \(index + 1) 页。")
                }
                if let raw = page.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                    return raw
                }
                guard let source = page.pageRef else {
                    throw ContentError("PDF", "第 \(index + 1) 页缺少可读取的页面内容。")
                }
                let bounds = source.getBoxRect(.cropBox)
                guard bounds.origin.x.isFinite, bounds.origin.y.isFinite, bounds.width.isFinite,
                    bounds.height.isFinite,
                    bounds.width > 0, bounds.height > 0,
                    bounds.width < 1e6, bounds.height < 1e6, source.rotationAngle.isMultiple(of: 90)
                else { throw ContentError("PDF", "页面尺寸无效，已停止识别。") }
                let scale = min(3.0, 3000 / max(bounds.width, bounds.height))
                // PDF page rotation is clockwise. The backing buffer must
                // match the displayed aspect ratio or a landscape scan can
                // lose both margins before it reaches Vision.
                let upright = source.rotationAngle.isMultiple(of: 180)
                let width = max(1, Int(((upright ? bounds.width : bounds.height) * scale).rounded(.up)))
                let height = max(1, Int(((upright ? bounds.height : bounds.width) * scale).rounded(.up)))
                let canvas = CGRect(x: 0, y: 0, width: width, height: height)
                guard
                    let context = CGContext(
                        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw ContentError("PDF", "无法准备扫描页。") }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(canvas)
                context.concatenate(
                    source.getDrawingTransform(.cropBox, rect: canvas, rotate: 0, preserveAspectRatio: true))
                context.drawPDFPage(source)
                guard let image = context.makeImage() else { throw ContentError("PDF", "无法识别扫描页。") }
                return try recognizeScan(image)
            }
            if !text.isEmpty { try collected.append(.init(text: text, page: index + 1)) }
            progress(index + 1, document.pageCount)
        }
        guard !collected.passages.isEmpty else { throw ContentError("PDF", "文档中没有可提取的文字。") }
        return .init(kind: .pdf, passages: collected.passages)
    }

    static func recognize(_ image: CGImage) throws -> String {
        try Task.checkCancellation()
        let request: VNRecognizeTextRequest
        do {
            request = try performRecognition(image, cpuOnly: false)
        } catch {
            // The default device may be unavailable, for example on a VM.
            // Only retry a failed Vision request, never a cancelled page or
            // a validation error from collecting the recognized text.
            try Task.checkCancellation()
            request = try performRecognition(image, cpuOnly: true)
        }
        try Task.checkCancellation()
        var page = ""
        for observation in request.results ?? [] {
            try Task.checkCancellation()
            guard let line = observation.topCandidates(1).first?.string, !line.isEmpty else { continue }
            let separator = page.isEmpty ? "" : "\n"
            guard line.utf8.count + separator.utf8.count <= ContentPath.maxText - page.utf8.count else {
                throw ContentError("文字识别", "这一页的文字超过 8 MiB，请拆分后导入。")
            }
            page.append(separator)
            page.append(line)
        }
        return page.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func performRecognition(_ image: CGImage, cpuOnly: Bool) throws -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        if cpuOnly {
            for (stage, devices) in try request.supportedComputeStageDevices {
                for case .cpu(let cpu) in devices {
                    request.setComputeDevice(.cpu(cpu), for: stage)
                    break
                }
            }
        }
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request
    }

    /// SpeechAnalyzer runs on device. Model installation is a separate,
    /// explicitly requested system download and never includes the recording.
    public static func transcribe(
        _ url: URL, locale: Locale, allowAssetDownload: Bool, progress: @escaping Progress
    ) async throws -> [StudyPassage] {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil,
            SpeechTranscriber.isAvailable,
            let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        else { throw ContentError("转录", "本机无法使用这种语言的语音识别，请选择其他语言或导入文字转录。") }
        let transcriber = SpeechTranscriber(
            locale: supported, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            guard allowAssetDownload else {
                throw ContentError("转录", "本机尚无该语言的识别资源。若要继续，请允许下载 Apple 语言资源。")
            }
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        guard duration.isFinite, (0.05...604_800).contains(duration) else {
            throw ContentError("转录", "录音时长无效或超过七天，请分段导入。")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let reader = Task {
            var collected = StudyPassageCollector()
            do {
                for try await part in transcriber.results {
                    try Task.checkCancellation()
                    guard part.isFinal else { continue }
                    let text = String(part.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let t0 = part.range.start.seconds
                    let t1 = part.range.end.seconds
                    let valid = t0.isFinite && t1.isFinite && t0 >= 0 && t1 > t0 && t1 <= duration + 1
                    try collected.append(.init(text: text, start: valid ? t0 : nil, end: valid ? t1 : nil))
                    if valid { progress(Int(t1), max(1, Int(duration))) }
                }
                return collected.passages
            } catch {
                // Stop decoding a long recording when receiving another result
                // would exceed the per-document budget.
                if !Task.isCancelled { await analyzer.cancelAndFinishNow() }
                throw error
            }
        }
        return try await withTaskCancellationHandler {
            do {
                if let time = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: time)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                let result = try await reader.value
                try Task.checkCancellation()
                guard !result.isEmpty else { throw ContentError("转录", "没有识别到语音，可换一种语言或导入转录。") }
                return result
            } catch {
                reader.cancel()
                await analyzer.cancelAndFinishNow()
                if !Task.isCancelled, case .failure(let cause) = await reader.result, cause is ContentError {
                    throw cause
                }
                throw error
            }
        } onCancel: {
            reader.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
#endif

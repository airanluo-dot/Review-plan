#if os(macOS)
import CoreGraphics
import ImageIO
import SwiftUI

/// Only immutable raster data crosses the actor boundary; a live PDF document
/// or NSImage is never shared across threads.
final class BoardRaster: NSObject, @unchecked Sendable {
    let image: CGImage
    let pageCount: Int

    init(image: CGImage, pageCount: Int = 1) {
        self.image = image
        self.pageCount = pageCount
    }
}

struct RasterRequest: Hashable, Sendable {
    let url: URL
    let revision: String
    let pixels: Int
    let page: Int
    let retry: Int
    var libraryRoot: URL? = nil
}

/// Serialize decodes to prevent a freshly exposed group of large photographs
/// from simultaneously materializing at full resolution.
actor BoardRasterCache {
    static let shared = BoardRasterCache()
    private let cache = NSCache<NSString, BoardRaster>()

    init() {
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 96
    }

    func load(_ request: RasterRequest) throws -> BoardRaster {
        try Task.checkCancellation()
        let url = request.url
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else {
            throw CocoaError(.fileReadNoPermission)
        }
        if let root = request.libraryRoot {
            // A formerly valid parent directory may have been replaced by a
            // link since the catalog was scanned. Check before cache use too.
            let base = root.standardizedFileURL
            let candidate = url.standardizedFileURL
            let prefix = base.pathComponents
            let components = candidate.pathComponents
            guard base.isFileURL, components.count > prefix.count, components.starts(with: prefix),
                try base.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
            else {
                throw CocoaError(.fileReadNoPermission)
            }
            var expected = base.resolvingSymlinksInPath()
            for part in components.dropFirst(prefix.count) { expected.appendPathComponent(part) }
            guard candidate.resolvingSymlinksInPath().path == expected.path else {
                throw CocoaError(.fileReadNoPermission)
            }
        }
        let attrs = try url.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey,
        ])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else {
            throw CocoaError(.fileReadNoPermission)
        }
        let stamp = attrs.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key =
            "\(url.absoluteString)|\(request.revision)|\(stamp)|\(attrs.fileSize ?? -1)|\(request.pixels)|\(request.page)"
            as NSString
        if request.retry == 0, let image = cache.object(forKey: key) { return image }
        let result: BoardRaster
        if url.pathExtension.lowercased() == "pdf" {
            result = try pdfPage(request)
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: request.pixels,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else {
                throw CocoaError(.fileReadCorruptFile)
            }
            result = BoardRaster(image: image)
        }
        try Task.checkCancellation()
        cache.setObject(result, forKey: key, cost: result.image.bytesPerRow * result.image.height)
        return result
    }

    private func pdfPage(_ request: RasterRequest) throws -> BoardRaster {
        guard let document = CGPDFDocument(request.url as CFURL), let page = document.page(at: request.page) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let rotated = page.rotationAngle % 180 != 0
        let longest = max(box.width, box.height)
        let width = max(1, Int((rotated ? box.height : box.width) / longest * CGFloat(request.pixels)))
        let height = max(1, Int((rotated ? box.width : box.height) / longest * CGFloat(request.pixels)))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileReadTooLarge) }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
        return BoardRaster(image: image, pageCount: document.numberOfPages)
    }
}

struct BoardAsset: View {
    let url: URL
    let revision: String
    let compact: Bool
    var libraryRoot: URL? = nil
    @State private var page = 1
    @State private var retry = 0
    @State private var scale: CGFloat = 1
    @State private var raster: BoardRaster?
    @State private var failed = false

    private func reset() {
        page = 1
        retry = 0
        scale = 1
    }

    static func supports(_ url: URL) -> Bool {
        url.isFileURL
            && ["pdf", "jpg", "jpeg", "png", "heic", "heif", "webp", "avif", "tif", "tiff", "gif", "bmp"]
                .contains(url.pathExtension.lowercased())
    }

    var body: some View {
        let request = RasterRequest(
            url: url, revision: revision, pixels: compact ? 768 : 2_560,
            page: page, retry: retry, libraryRoot: libraryRoot)
        Group {
            if let raster {
                let image = Image(decorative: raster.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("\(url.lastPathComponent)，第 \(page) 页，共 \(raster.pageCount) 页")
                if compact {
                    image
                } else {
                    VStack {
                        GeometryReader { proxy in
                            ScrollView([.horizontal, .vertical]) {
                                image.frame(width: proxy.size.width * scale, height: proxy.size.height * scale)
                            }
                        }
                        HStack {
                            if raster.pageCount > 1 {
                                Button("上一页") { page -= 1 }.disabled(page == 1)
                                Text("\(page) / \(raster.pageCount)").monospacedDigit()
                                Button("下一页") { page += 1 }.disabled(page >= raster.pageCount)
                            }
                            Spacer()
                            Button("缩小") { scale = max(1, scale / 1.25) }.disabled(scale <= 1)
                            Button("放大") { scale = min(4, scale * 1.25) }.disabled(scale >= 4)
                        }
                    }
                }
            } else if failed {
                VStack(spacing: 6) {
                    Text("无法预览 \(url.lastPathComponent)").lineLimit(2)
                    Text("原文件未修改。请检查权限和文件格式。").font(.caption).foregroundStyle(.secondary)
                    if !compact { Button("重新载入") { retry += 1 } }
                }
            } else {
                ProgressView().controlSize(.small).accessibilityLabel("正在载入附件")
            }
        }
        .onChange(of: url) { _, _ in reset() }
        .onChange(of: revision) { _, _ in reset() }
        .task(id: request) {
            raster = nil
            failed = false
            do {
                let image = try await BoardRasterCache.shared.load(request)
                try Task.checkCancellation()
                raster = image
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
#endif

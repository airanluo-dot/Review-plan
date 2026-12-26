import AppKit
import SwiftUI

struct AttachmentImage: View {
    @StateObject private var viewer: ImageReader

    init(image: CGImage, originalSide: Int, name: String) {
        _viewer = StateObject(wrappedValue: ImageReader(image, originalSide: originalSide, name: name))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if viewer.reduced {
                    Label("已限制预览分辨率", systemImage: "photo")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help("为限制内存占用，预览使用缩小的副本。原件未修改。")
                }
                Spacer()
                AttachmentZoomBar(scale: viewer.scale, limits: viewer.limits, change: viewer.zoom)
            }
            .controlSize(.small)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            Divider()
            AttachmentNativeView(view: viewer.scroll)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .help("使用触控板捏合缩放，双指滚动或方向键移动")
        }
    }
}

@MainActor private final class ImageReader: NSObject, ObservableObject {
    let scroll = ZoomScrollView()
    private let originalScale: CGFloat
    var reduced: Bool { originalScale > 1 }
    var limits: ClosedRange<CGFloat> {
        (scroll.minMagnification / originalScale)...(scroll.maxMagnification / originalScale)
    }
    @Published private(set) var scale: CGFloat = 1

    init(_ image: CGImage, originalSide: Int, name: String) {
        originalScale = CGFloat(originalSide) / CGFloat(max(image.width, image.height))
        super.init()
        let size = NSSize(width: image.width, height: image.height)
        let photo = NSImageView(frame: NSRect(origin: .zero, size: size))
        photo.image = NSImage(cgImage: image, size: size)
        photo.isEditable = false
        photo.setAccessibilityLabel(name)
        scroll.contentView = CenteredClipView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = .windowBackgroundColor
        scroll.documentView = photo
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.005
        scroll.maxMagnification = max(4, originalScale * 4)
        scroll.setAccessibilityLabel("图片预览")
        scroll.onFit = { [weak self] in self?.scheduleScaleUpdate() }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(beginZoom(_:)), name: NSScrollView.willStartLiveMagnifyNotification,
                           object: scroll)
        center.addObserver(self, selector: #selector(endZoom(_:)), name: NSScrollView.didEndLiveMagnifyNotification,
                           object: scroll)
    }

    func zoom(_ action: AttachmentZoom) {
        scroll.fitting = false
        let value: CGFloat
        switch action {
        case .decrease: value = scroll.magnification / 1.25
        case .increase: value = scroll.magnification * 1.25
        case .actual: value = originalScale
        case .fit:
            scroll.fitting = true
            scroll.fit()
            return
        }
        let bounds = scroll.contentView.bounds
        scroll.setMagnification(value, centeredAt: NSPoint(x: bounds.midX, y: bounds.midY))
        scheduleScaleUpdate()
    }

    @objc private func beginZoom(_ notification: Notification) { scroll.fitting = false }
    @objc private func endZoom(_ notification: Notification) { scheduleScaleUpdate() }

    private func scheduleScaleUpdate() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let next = self.scroll.magnification / self.originalScale
            if self.scale != next { self.scale = next }
        }
    }
}

private final class CenteredClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var result = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return result }
        if document.frame.width < result.width { result.origin.x = (document.frame.width - result.width) / 2 }
        if document.frame.height < result.height { result.origin.y = (document.frame.height - result.height) / 2 }
        return result
    }
}

private final class ZoomScrollView: NSScrollView {
    var fitting = true
    var onFit: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        if fitting { fit() }
    }

    func fit() {
        guard let document = documentView, contentView.frame.width > 0, contentView.frame.height > 0 else { return }
        let size = document.frame.size
        let factor = min(1, contentView.frame.width / size.width, contentView.frame.height / size.height)
        let next = max(factor, minMagnification)
        if abs(magnification - next) > 0.0001 {
            setMagnification(next, centeredAt: NSPoint(x: size.width / 2, y: size.height / 2))
        }
        let proposal = NSRect(origin: .zero, size: contentView.bounds.size)
        let origin = contentView.constrainBoundsRect(proposal).origin
        if contentView.bounds.origin != origin {
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
        }
        onFit?()
    }

    override func keyDown(with event: NSEvent) {
        let step = 40 / magnification
        var bounds = contentView.bounds
        let vertical: CGFloat = contentView.isFlipped ? 1 : -1
        switch event.specialKey {
        case .leftArrow: bounds.origin.x -= step
        case .rightArrow: bounds.origin.x += step
        case .upArrow: bounds.origin.y -= vertical * step
        case .downArrow: bounds.origin.y += vertical * step
        case .pageUp: bounds.origin.y -= vertical * bounds.height
        case .pageDown: bounds.origin.y += vertical * bounds.height
        default: super.keyDown(with: event); return
        }
        contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(contentView)
    }
}

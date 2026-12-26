import AppKit
import PDFKit
import SwiftUI

struct AttachmentPDF: View {
    @StateObject private var reader: PDFReader
    @State private var showThumbnails = true

    init(document: PDFDocument, name: String) {
        _reader = StateObject(wrappedValue: PDFReader(document, name: name))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Toggle(isOn: $showThumbnails) {
                    Label("缩略图", systemImage: "sidebar.left")
                        .labelStyle(.iconOnly)
                }
                .toggleStyle(.button)
                .help(showThumbnails ? "隐藏缩略图" : "显示缩略图")
                .accessibilityIdentifier("pdf-thumbnails")
                Button("上一页", systemImage: "chevron.up") { reader.go(to: reader.page - 1) }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(.pageUp, modifiers: [])
                    .disabled(reader.page == 1)
                    .help("上一页 (Page Up)")
                HStack(spacing: 4) {
                    TextField(
                        "页码", value: Binding(get: { reader.page }, set: { reader.go(to: $0) }),
                        format: .number.grouping(.never)
                    )
                    .multilineTextAlignment(.trailing)
                    .frame(width: 48)
                    .accessibilityIdentifier("pdf-page")
                    .help("输入页码，按 Return 跳转")
                    Text("/ \(reader.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityLabel("共 \(reader.count) 页")
                }
                Button("下一页", systemImage: "chevron.down") { reader.go(to: reader.page + 1) }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(.pageDown, modifiers: [])
                    .disabled(reader.page >= reader.count)
                    .help("下一页 (Page Down)")
                    .accessibilityIdentifier("pdf-next")
                Spacer(minLength: 4)
                AttachmentZoomBar(scale: reader.scale, limits: reader.limits, change: reader.zoom)
            }
            .controlSize(.small)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            if reader.blocked {
                Text("为保护隐私，预览已阻止文档中的外部操作。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
            }
            Divider()
            HStack(spacing: 0) {
                if showThumbnails {
                    PDFContainer(view: reader.thumbnails)
                        .frame(width: 128)
                    Divider()
                }
                PDFContainer(view: reader.pdf)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Keep PDFKit's intrinsic size and auto-scale changes out of SwiftUI's
/// proposal loop. Only the final AppKit frame may resize the actual page.
private struct PDFContainer: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> Host {
        Host(view)
    }
    func updateNSView(_ nsView: Host, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        let proposed = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 520, height: 400))
        return CGSize(
            width: proposed.width.isFinite ? proposed.width : 520,
            height: proposed.height.isFinite ? proposed.height : 400)
    }

    final class Host: NSView {
        let hosted: NSView
        init(_ view: NSView) {
            self.hosted = view
            super.init(frame: view.frame)
            autoresizesSubviews = false
            addSubview(hosted)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            if bounds.width > 1, bounds.height > 1, hosted.frame != bounds {
                hosted.frame = bounds
            }
        }
    }
}

/// Owns one PDFKit view pair for the lifetime of this sheet. Never writes to the PDF.
@MainActor private final class PDFReader: NSObject, ObservableObject, @preconcurrency PDFViewDelegate {
    let pdf = LocalPDFView(frame: NSRect(x: 0, y: 0, width: 520, height: 400))
    let thumbnails = PDFThumbnailView(frame: NSRect(x: 0, y: 0, width: 128, height: 400))
    let count: Int
    let limits: ClosedRange<CGFloat> = 0.05...8
    @Published private(set) var page = 1
    @Published private(set) var scale: CGFloat = 1
    @Published private(set) var blocked = false

    init(_ document: PDFDocument, name: String) {
        count = document.pageCount
        super.init()
        pdf.delegate = self
        pdf.onBlocked = { [weak self] in self?.blocked = true }
        pdf.setAccessibilityLabel(name)
        pdf.displayMode = .singlePageContinuous
        pdf.displayDirection = .vertical
        pdf.document = document
        pdf.minScaleFactor = limits.lowerBound
        pdf.maxScaleFactor = limits.upperBound
        pdf.autoScales = true
        thumbnails.pdfView = pdf
        thumbnails.thumbnailSize = NSSize(width: 96, height: 126)
        thumbnails.maximumNumberOfColumns = 1
        thumbnails.allowsDragging = false
        thumbnails.allowsMultipleSelection = false
        thumbnails.setAccessibilityLabel("讲义缩略图")
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: name, object: pdf)
        }
        synchronize()
    }

    @objc private func changed(_ notification: Notification) {
        // PDFKit can notify during the layout of its SwiftUI host.
        DispatchQueue.main.async { [weak self] in self?.synchronize() }
    }

    private func synchronize() {
        if let document = pdf.document, let current = pdf.currentPage {
            let index = document.index(for: current)
            if (0..<count).contains(index), page != index + 1 { page = index + 1 }
        }
        let shown = (pdf.scaleFactor * 100).rounded() / 100
        if shown.isFinite && shown > 0 && scale != shown { scale = shown }
    }

    func go(to number: Int) {
        let bounded = min(count, max(1, number))
        guard let next = pdf.document?.page(at: bounded - 1) else { return }
        pdf.go(to: next)
        synchronize()
    }

    func zoom(_ action: AttachmentZoom) {
        switch action {
        case .fit:
            pdf.autoScales = true
            let target = pdf.scaleFactorForSizeToFit
            if target > 0 { pdf.scaleFactor = target }
            pdf.autoScales = true
        case .actual: setScale(1)
        case .increase: setScale(pdf.scaleFactor * 1.25)
        case .decrease: setScale(pdf.scaleFactor / 1.25)
        }
        synchronize()
    }

    private func setScale(_ scale: CGFloat) {
        pdf.autoScales = false
        pdf.scaleFactor = min(limits.upperBound, max(limits.lowerBound, scale))
    }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) { blocked = true }
    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) { blocked = true }
}

/// Only an internal page destination is allowed to execute from an untrusted lecture.
private final class LocalPDFView: PDFView {
    var onBlocked: (() -> Void)?

    override func perform(_ action: PDFAction) {
        guard let local = action as? PDFActionGoTo else {
            onBlocked?()
            return
        }
        go(to: local.destination)
    }
}

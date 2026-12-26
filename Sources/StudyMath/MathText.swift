#if os(macOS)
import AppKit
import SwiftUI

/// Native, selectable Markdown with inline and display mathematics.
/// Attachments and links never launch a URL automatically. The client must
/// resolve the supplied original target against its own validated manifest.
public struct MathText: View {
    private let markdown: String
    private let size: CGFloat
    private let highlight: String
    private let onLink: ((String) -> Void)?

    public init(_ markdown: String, size: CGFloat = 17, highlight: String = "", onLink: ((String) -> Void)? = nil) {
        self.markdown = markdown
        self.size = size
        self.highlight = highlight
        self.onLink = onLink
    }

    /// Read-only embedded previews cannot pan independently. Hosts supply
    /// their actual action instead of displaying a nonfunctional scroll hint.
    package static func preview(
        _ markdown: String, size: CGFloat = 17, maximumHeight: CGFloat,
        overflowHint: String
    ) -> some View {
        ReadingView(
            markdown: markdown, origin: .init(), size: size, highlight: "", onLink: nil,
            overflowHint: overflowHint, maximumHeight: maximumHeight
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
    }

    public var body: some View {
        Group {
            if ReadingSection.requiresPaging(markdown) {
                LongReadingView(markdown: markdown, size: size, highlight: highlight, onLink: onLink)
            } else {
                ReadingView(markdown: markdown, origin: .init(), size: size, highlight: highlight, onLink: onLink)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LongReadingView: View {
    let markdown: String
    let size: CGFloat
    let highlight: String
    let onLink: ((String) -> Void)?
    @State private var prepared: (source: String, sections: [ReadingSection])?

    var body: some View {
        Group {
            if let prepared, prepared.source == markdown {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(prepared.sections) { section in
                        ReadingView(
                            markdown: section.markdown, origin: section.position, size: size, highlight: highlight,
                            onLink: onLink)
                    }
                }
            } else {
                ProgressView("正在排版长文…").controlSize(.small)
            }
        }
        .task(id: markdown) {
            let source = markdown
            let worker = Task.detached(priority: .userInitiated) { try ReadingSection.plan(source) }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, case .success(let sections) = result else { return }
            prepared = (source, sections)
        }
    }
}

private struct ReadingView: NSViewRepresentable {
    let markdown: String
    let origin: MathPosition
    let size: CGFloat
    let highlight: String
    let onLink: ((String) -> Void)?

    var overflowHint: String?
    var maximumHeight: CGFloat?

    func makeNSView(context: Context) -> ReadingScroll {
        ReadingScroll(frame: .zero)
    }

    func updateNSView(_ nsView: ReadingScroll, context: Context) {
        nsView.overflowHint = overflowHint
        nsView.maximumHeight = maximumHeight
        nsView.update(markdown: markdown, size: size, highlight: highlight, origin: origin, onLink: onLink)
    }

    static func dismantleNSView(_ nsView: ReadingScroll, coordinator: ()) {
        nsView.reader.onLink = nil
        nsView.reader.setAccessibilityCustomActions(nil)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReadingScroll, context: Context) -> CGSize? {
        nsView.preferredSize(width: proposal.width)
    }
}
#endif

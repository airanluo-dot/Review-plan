import AppKit
import StudyCore
import StudyStore
import SwiftUI

/// Long raw versions remain selectable and searchable without interpreting
/// Markdown links. SwiftUI owns the version and comparison mode; AppKit owns
/// only the read-only text system, its selection and the inline Find bar.
private struct VersionText: NSViewRepresentable {
    let text: String
    let label: String
    let identifier: String
    let ranges: [NSRange]
    let findRequest: Int

    final class Coordinator {
        var shown: String?
        var highlights = [NSRange]()
        var lastFind = 0
    }

    func makeCoordinator() -> Coordinator { .init() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let field = scroll.documentView as? NSTextView {
            field.isEditable = false
            field.isSelectable = true
            field.isRichText = false
            field.isAutomaticLinkDetectionEnabled = false
            field.usesFindBar = true
            field.isIncrementalSearchingEnabled = true
            field.textContainerInset = NSSize(width: 8, height: 10)
            field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            field.setAccessibilityLabel(label)
            field.setAccessibilityIdentifier(identifier)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? NSTextView else { return }
        let state = context.coordinator
        if state.shown?.utf8.elementsEqual(text.utf8) != true {
            field.string = text
            state.shown = text
            state.highlights = []
            field.scrollToBeginningOfDocument(nil)
        }
        if state.highlights != ranges, let storage = field.textStorage {
            storage.beginEditing()
            storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
            for range in ranges where range.upperBound <= storage.length {
                storage.addAttribute(
                    .backgroundColor, value: NSColor.systemOrange.withAlphaComponent(0.2), range: range)
            }
            storage.endEditing()
            state.highlights = ranges
            if let first = ranges.first { field.scrollRangeToVisible(first) }
        }
        if findRequest != state.lastFind {
            state.lastFind = findRequest
            let command = NSMenuItem()
            command.tag = NSTextFinder.Action.showFindInterface.rawValue
            field.window?.makeFirstResponder(field)
            field.performFindPanelAction(command)
        }
    }
}

private struct VersionColumn: View {
    let title: String
    let bodyText: String
    let identifier: String
    var ranges: [NSRange] = []
    @State private var findRequest = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline).lineLimit(1)
                if !ranges.isEmpty {
                    Text("差异 \(ranges.count) 行").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.85).help("有 \(ranges.count) 行不同")
                        .accessibilityLabel("有 \(ranges.count) 行不同")
                }
                Spacer(minLength: 2)
                Button("查找", systemImage: "magnifyingglass") { findRequest += 1 }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .accessibilityLabel("在\(title)中查找")
                    .accessibilityIdentifier(identifier + ".find")
                    .help("在\(title)中查找文字")
            }
            VersionText(
                text: bodyText, label: title, identifier: identifier, ranges: ranges, findRequest: findRequest
            )
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }.frame(minWidth: 125)
    }
}

private struct ReviewDifferences: Sendable {
    var left = [NSRange]()
    var right = [NSRange]()
    var abbreviated = false

    /// Display-only, bounded line highlighting. The store always resolves
    /// identity and merge decisions by UUID and complete object versions.
    static func compare(_ text: String, _ incoming: String) -> Self {
        guard !text.utf8.elementsEqual(incoming.utf8) else { return .init() }
        guard text.utf8.count < 524_288, incoming.utf8.count < 524_288 else { return .init(abbreviated: true) }
        func lines(_ value: String) -> (ranges: [NSRange], items: [Data]) {
            let source = value as NSString
            var ranges = [NSRange](), items = [Data]()
            var offset = 0
            while offset < source.length, items.count <= 1_500, !Task.isCancelled {
                let range = source.lineRange(for: NSRange(location: offset, length: 0))
                guard range.length > 0 else { break }
                ranges.append(range)
                items.append(Data(source.substring(with: range).utf8))
                offset = range.upperBound
            }
            return (ranges, items)
        }
        let a = lines(text), b = lines(incoming)
        guard !Task.isCancelled, a.items.count <= 1_500, b.items.count <= 1_500,
            a.items.count * b.items.count <= 1_000_000
        else { return .init(abbreviated: true) }
        var changes = Self()
        for change in b.items.difference(from: a.items) {
            switch change {
            case .remove(let offset, _, _): changes.left.append(a.ranges[offset])
            case .insert(let offset, _, _): changes.right.append(b.ranges[offset])
            }
        }
        changes.left.sort { $0.location < $1.location }
        return changes
    }
}

/// Start with the actual learning text. Keep source mode available for
/// marker, metadata and identity inspection, and make it the default whenever
/// a concise representation would obscure the only difference.
private struct ReviewPresentation: Sendable {
    let local: String
    let remote: String
    let base: String
    let simplified: Bool
    let changes: ReviewDifferences

    init(_ comparison: CloudComparison, raw: Bool) {
        let left = Self.content(comparison.local)
        let right = Self.content(comparison.remote)
        let before = Self.content(comparison.base)
        let hiddenDifference =
            left.utf8.elementsEqual(right.utf8)
            && !comparison.local.utf8.elementsEqual(comparison.remote.utf8)
        simplified =
            !hiddenDifference
            && (left != comparison.local || right != comparison.remote || before != comparison.base)
        let source = raw || !simplified
        local = source ? comparison.local : left
        remote = source ? comparison.remote : right
        base = source ? comparison.base : before
        changes = ReviewDifferences.compare(local, remote)
    }

    private static func content(_ value: String) -> String {
        if value.hasPrefix("<!-- module "),
            let module = try? Markdown.parse(value, at: "对照.md"), !module.header.isReadOnly
        {
            let title = module.header.title.map { $0 + "\n\n" } ?? ""
            return title + module.blocks.map(\.text).joined(separator: "\n\n")
        }
        if value.hasPrefix("{"), value.utf8.count <= ContentPath.maxText,
            let fields = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
            fields["schemaVersion"] as? Int == 1, fields["entityId"] is String,
            let note = fields["note"] as? String, let favorite = fields["favorite"] as? Bool,
            let mastery = fields["mastery"] as? String
        {
            return (favorite ? "已收藏" : "未收藏") + " · " + mastery + "\n\n" + (note.isEmpty ? "尚无备注" : note)
        }
        return value
    }
}

struct CloudReviewComparison: View {
    let comparison: CloudComparison
    let history: Bool
    var paths: [String] = []
    @State private var mode = 0
    @State private var raw = false
    @State private var display: ReviewPresentation?
    private var changes: ReviewDifferences { display?.changes ?? .init() }
    private var identifier: String { history ? "cloud.history" : "cloud.conflict" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("查看版本", selection: $mode) {
                    Text("两份对照").tag(0)
                    if !history { Text("共同版本").tag(1) }
                    Text(history ? "变更清单" : "相关文件").tag(2)
                }
                .labelsHidden().pickerStyle(.segmented)
                .accessibilityIdentifier(identifier + ".mode")
                Spacer(minLength: 4)
                if display?.simplified == true && mode != 2 {
                    Toggle("完整原文", isOn: $raw).controlSize(.small)
                        .accessibilityIdentifier(identifier + ".source")
                        .help("显示原文中的身份标记和全部元数据")
                }
            }

            if mode == 0 {
                HStack(spacing: 10) {
                    VersionColumn(
                        title: history ? "当前版本" : "本机版本", bodyText: display?.local ?? comparison.local,
                        identifier: identifier + ".localText", ranges: changes.left)
                    VersionColumn(
                        title: history ? "历史版本" : "云端版本", bodyText: display?.remote ?? comparison.remote,
                        identifier: identifier + ".remoteText", ranges: changes.right)
                }
                if changes.abbreviated {
                    Text("文档较长，已展示两份原文。可在各自的版本中查找文字。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if mode == 1 {
                VersionColumn(
                    title: "双方修改前的版本", bodyText: display?.base ?? comparison.base,
                    identifier: identifier + ".baseText")
            } else {
                VersionColumn(
                    title: history ? "恢复时将变动的文件" : "这组修改涉及的文件",
                    bodyText: history
                        ? (comparison.base.isEmpty ? "内容一致，无需恢复。" : comparison.base)
                        : paths.joined(separator: "\n"),
                    identifier: identifier + ".paths")
            }
        }
        .task(id: raw) {
            let worker = Task.detached(priority: .userInitiated) { [comparison, raw] in
                ReviewPresentation(comparison, raw: raw)
            }
            let fresh = await withTaskCancellationHandler(
                operation: { await worker.value }, onCancel: { worker.cancel() })
            if !Task.isCancelled { display = fresh }
        }
    }
}

import Foundation
import StudyStore
import SwiftUI

enum CloudReviewInfo {
    private static func category(_ path: String) -> String? {
        let file = (path as NSString).lastPathComponent as NSString
        guard file.pathExtension == "json", UUID(uuidString: file.deletingPathExtension) != nil else { return nil }
        return ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
    }

    static func title(_ path: String) -> String {
        let filename = (path as NSString).lastPathComponent
        if filename == "review.json" {
            return ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        }
        if category(path) == "boards" { return "私人白板" }
        if category(path) == "entries" { return "学习记录" }
        if category(path) == "time-overrides" { return "个人时间" }
        if category(path) == "file-times" { return "原始文件时间" }
        if category(path) == "positions" { return "续读位置" }
        if path == VaultManifest.path { return "资料库信息" }
        return filename
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func symbol(_ path: String) -> String {
        if path.hasSuffix("/review.json") { return "folder" }
        if category(path) == "boards" { return "scribble.variable" }
        if category(path) == "entries" { return "bookmark" }
        if category(path) == "time-overrides" || category(path) == "file-times" { return "calendar.badge.clock" }
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "heif", "heic", "tif", "tiff", "webp": return "photo"
        case "m4a", "mp3", "aac", "wav", "caf": return "waveform"
        case "pdf": return "doc.richtext"
        default: return "doc.text"
        }
    }

    static func blocked(_ summary: CloudSummary?) -> String? {
        guard let summary, let binding = summary.binding else { return "请先连接资料库。" }
        if binding.disconnected { return "已断开连接，请先重新连接资料库。" }
        if binding.paused { return "已暂停同步。请先继续同步。" }
        if !binding.repository.canWrite { return "当前仓库只允许读取。" }
        if summary.pendingBatch || summary.pendingOperation { return "有上一次操作等待确认，请先重试同步。" }
        if !summary.conflicts.isEmpty { return "请先处理冲突，再进行这项操作。" }
        if binding.confirmedCommit == nil { return "请先完成首次同步。" }
        return nil
    }
}

struct CloudReviewRow: View {
    let name: String
    let subtitle: String
    let symbol: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 17).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(
                        .middle)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct CloudReviewNote: View {
    let text: String
    var warning = false
    var body: some View {
        Label {
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: warning ? "exclamationmark.triangle" : "info.circle")
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

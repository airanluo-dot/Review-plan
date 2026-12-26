import Foundation
import StudyCore

/// Prepare a readable copy of loose Markdown. Only the explicitly selected
/// batch is eligible for resolving a relative link. The raw bytes are immutable.
struct LooseDocument {
    let text: String
    let attachments: Files
    let consumed: Set<String>

    init(name: String, data: Data, candidates: Files) throws {
        guard let original = String(data: data, encoding: .utf8) else { throw ContentError(name, "需要 UTF-8 文本") }
        let parent = (name as NSString).deletingLastPathComponent
        let pattern = try NSRegularExpression(pattern: #"\]\(([^)\r\n]*)\)"#)
        let input = original as NSString
        let output = NSMutableString(string: original)
        let matches = pattern.matches(in: original, range: NSRange(location: 0, length: input.length))
        var gathered = Files()
        var used = Set<String>()
        for match in matches.reversed() {
            let range = match.range(at: 1)
            let target = input.substring(with: range)
            let lower = target.lowercased()
            if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("#") { continue }
            guard var raw = target.removingPercentEncoding else { throw ContentError(name, "无效的附件路径") }
            if raw.hasPrefix("./") { raw.removeFirst(2) }
            try ContentPath.validate(raw)
            let path = parent.isEmpty ? raw : parent + "/" + raw
            guard path != name, let bytes = candidates[path] else {
                throw ContentError(name, "找不到「\(raw)」。请一起选择原文和附件，或选择它们的上级文件夹。")
            }
            let local = raw.hasPrefix("附件/") ? raw : "附件/" + raw
            guard gathered[local] == nil || gathered[local] == bytes else {
                throw ContentError(name, "同名附件内容不同，请先核对原件")
            }
            used.insert(path)
            gathered[local] = bytes
            let escaped = local.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(
                of: ")", with: "%29")
            output.replaceCharacters(in: range, with: escaped)
        }
        self.text = output as String
        self.attachments = gathered
        self.consumed = used
    }
}

import Foundation
import StudyCore

/// Prepare a readable copy of loose Markdown. Only the explicitly selected
/// batch is eligible for resolving a relative link. The raw bytes are immutable.
struct LooseDocument {
    let text: String
    let attachments: Files
    let streams: [String: DiskFile]
    let consumed: Set<String>

    init(name: String, data: Data, candidates: Files, originals: [String: DiskFile] = [:]) throws {
        guard let original = String(data: data, encoding: .utf8) else { throw ContentError(name, "需要 UTF-8 文本") }
        let parent = (name as NSString).deletingLastPathComponent
        let input = original as NSString
        let output = NSMutableString(string: original)
        var gathered = Files()
        var large = [String: DiskFile]()
        var used = Set<String>()
        for range in try Markdown.localTargets(in: original).reversed() {
            let target = input.substring(with: range)
            guard var raw = target.removingPercentEncoding else { throw ContentError(name, "无效的附件路径") }
            if raw.hasPrefix("./") { raw.removeFirst(2) }
            try ContentPath.validate(raw)
            let path = parent.isEmpty ? raw : parent + "/" + raw
            guard path != name, candidates[path] != nil || originals[path] != nil else {
                throw ContentError(name, "找不到「\(raw)」。请一起选择原文和附件，或选择它们的上级文件夹。")
            }
            let local = raw.hasPrefix("附件/") ? raw : "附件/" + raw
            if let file = originals[path] {
                guard gathered[local] == nil, large[local] == nil || large[local] == file else {
                    throw ContentError(name, "同名附件来自不同原件，请先核对。")
                }
                large[local] = file
            } else if let bytes = candidates[path] {
                guard large[local] == nil, gathered[local] == nil || gathered[local] == bytes else {
                    throw ContentError(name, "同名附件内容不同，请先核对原件")
                }
                gathered[local] = bytes
            }
            used.insert(path)
            let escaped = local.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(
                of: ")", with: "%29")
            output.replaceCharacters(in: range, with: escaped)
        }
        self.text = output as String
        self.attachments = gathered
        self.streams = large
        self.consumed = used
    }
}

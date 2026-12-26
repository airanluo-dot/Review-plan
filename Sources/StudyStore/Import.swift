import Foundation
import StudyCore

public enum LocalImport {
    static func receipt(for name: String, bytes: Data) -> String {
        Digest.of(Data((name + "\n" + Digest.of(bytes)).utf8))
    }

    public static func collect(_ urls: [URL]) throws -> Files {
        var files = Files()
        func add(_ bytes: Data, _ path: String) throws {
            guard !path.components(separatedBy: "/").contains(where: ContentPath.ignored) else {
                throw ContentError(path, "规则文件和生成物无法作为学习资料导入")
            }
            guard files[path] == nil else { throw ContentError(path, "同批次文件同名，请分开导入") }
            files[path] = bytes
        }
        for url in urls {
            try Task.checkCancellation()
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if attrs[.type] as? FileAttributeType == .typeDirectory {
                let tree = try FileTree.read(url)
                for (path, bytes) in tree {
                    try add(
                        bytes,
                        urls.count == 1 && tree[ContentPath.metadata] == nil
                            ? path : url.lastPathComponent + "/" + path)
                }
            } else {
                let info = try Stamp.inspect(url)
                guard info.size <= ContentPath.maxFile else { throw ContentError(url.lastPathComponent, "文件过大") }
                try add(Data(contentsOf: url), url.lastPathComponent)
                guard info == (try Stamp.inspect(url)) else { throw ContentError(url.lastPathComponent, "文件仍在修改") }
            }
            try ContentPath.validateFiles(files)
        }
        return files
    }
}

extension Library {
    public func check(urls: [URL]) throws -> UpdatePlan {
        for url in urls {
            try FileTree.disjoint(home, url)
            if url.standardizedFileURL == root { throw ContentError(root.path, "当前资料库已打开，请使用重新扫描") }
        }
        return try check(files: LocalImport.collect(urls))
    }

    func prepare(files: Files, current: Snapshot, source: String?, revision: String?) throws -> UpdatePlan {
        try ContentPath.validateFiles(files)
        var staged = Files()
        var loose = Files()
        var imports = [String: [UUID]]()
        for (path, bytes) in files {
            let ext = (path as NSString).pathExtension.lowercased()
            let parts = path.components(separatedBy: "/")
            let managed = parts.count >= 4 && files[parts.prefix(3).joined(separator: "/") + "/review.json"] != nil
            if (managed && parts.count >= 5 && parts[3] == "附件") || parts.last == ContentPath.metadata
                || (bytes.starts(with: "<!-- module".utf8) && parts.count == 4)
            {
                staged[path] = bytes
            } else if ContentPath.attachmentTypes.contains(ext) {
                guard !bytes.starts(with: "<!-- block ".utf8) else { throw ContentError(path, "缺少模块头，请恢复原 UUID") }
                loose[path] = bytes
            } else {
                throw ContentError(path, "不支持此文件类型。请检查资料包。")
            }
        }
        if !loose.isEmpty {
            let inbox = "待整理"
            let unit = inbox + "/未分类"
            for (path, id) in [(inbox, Catalog.inboxID), (unit, Catalog.unfiledID)] {
                let key = path + "/review.json"
                if staged[key] == nil { staged[key] = try Header(id: id).encoded() }
                guard try Header.read(staged[key]!, at: key).id == id else {
                    throw ContentError(key, "待整理目录已被另一课程占用")
                }
            }
            var used = Set<String>()
            var prepared = [String: LooseDocument]()
            for (name, data) in loose where name.lowercased().hasSuffix(".md") {
                let doc = try LooseDocument(name: name, data: data, candidates: loose)
                prepared[name] = doc
                used.formUnion(doc.consumed)
            }
            for (name, data) in loose.sorted(by: { $0.key < $1.key }) {
                if used.contains(name), prepared[name] == nil { continue }
                try Task.checkCancellation()
                try Catalog.validateAttachment(data, at: name)
                let file = (name as NSString).lastPathComponent
                let title = (file as NSString).deletingPathExtension
                let ext = (file as NSString).pathExtension.lowercased()
                let fingerprint = LocalImport.receipt(for: name, bytes: data)
                // The receipt proves this exact import already happened. A changed file does not inherit it.
                let ids = current.personal.imports[fingerprint] ?? [UUID(), UUID(), UUID()]
                guard ids.count == 3 else { throw ContentError(name, "导入凭据损坏，请从备份恢复") }
                imports[fingerprint] = ids
                let folder = unit + "/资料-" + ids[0].uuidString
                staged[folder + "/review.json"] = try Header(id: ids[0], title: title).encoded()
                let raw = "附件/" + file
                for (asset, bytes) in prepared[name]?.attachments ?? [:] {
                    guard asset != raw else { throw ContentError(name, "原件与引用的附件同名，请重新命名") }
                    staged[folder + "/" + asset] = bytes
                }
                staged[folder + "/" + raw] = data
                if let doc = prepared[name], data.starts(with: "<!-- module ".utf8) {
                    staged[folder + "/正文.md"] = Data(doc.text.utf8)
                    continue
                }
                let isText = ["txt", "md"].contains(ext)
                let link = raw.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
                let body =
                    isText ? (prepared[name]?.text ?? String(decoding: data, as: UTF8.self)) : "[查看原件](\(link))"
                if isText && (body.contains("<!-- block ") || body.contains("<!-- module ")) {
                    throw ContentError(name, "散件包含未配对的受管标记，请核对原 ID")
                }
                let meta = Header(id: ids[1], title: title, kind: isText ? "text" : "attachment", source: raw)
                let doc = try Markdown.make(header: meta, blocks: [(ids[2], body)])
                staged[folder + "/正文.md"] = Data(doc.utf8)
            }
        }
        // Loose batches are additive. Absence in a later drag is never a deletion request.
        let managed = try staged.filter {
            $0.key.components(separatedBy: "/").count == 2 && $0.key.hasSuffix("/review.json")
        }
        .map { try Header.read($0.value, at: $0.key).id.uuidString }
        let batchID = (Array(imports.keys) + managed).sorted().joined(separator: ":")
        let key = source ?? (imports.isEmpty ? nil : "local:" + Digest.of(Data(batchID.utf8)))
        return try UpdatePlan(
            root: root, current: current, files: tree.files, staged: staged,
            source: key, revision: revision, imports: imports)
    }
}

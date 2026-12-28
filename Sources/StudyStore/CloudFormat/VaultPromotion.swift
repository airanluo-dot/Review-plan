import Foundation
import StudyCore

/// Name allocation is explicit and confined to the target course. Candidates
/// are checked against all aliases, including files that differ only by case.
struct VaultNames {
    var keys: Set<String>

    init(_ snapshot: VaultSnapshot) {
        keys = Set(snapshot.files.keys.map(ContentPath.key))
    }

    mutating func next(_ path: String, directory: Bool = false) throws -> String {
        let ext = directory ? "" : (path as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        let stem = String(path.dropLast(suffix.count))
        var candidate = path, counter = 1
        while !keys.insert(ContentPath.key(candidate + (directory ? "/review.json" : ""))).inserted {
            counter += 1
            candidate = stem + " " + String(counter) + suffix
        }
        try ContentPath.validate(candidate)
        return candidate
    }

    static func name(_ name: String) throws -> String {
        try ContentPath.validate(name)
        guard !name.contains("/"), !ContentPath.ignored(name) else {
            throw ContentError(name, "请使用有效的资料名称。")
        }
        return name
    }
}

extension VaultFormat {
    /// Promotions stage the complete result before the caller performs a single
    /// expected-head publication. Already consumed items return their persisted
    /// immutable mapping. A competing destination never imports a second copy.
    public func promote(
        snapshot: VaultSnapshot, intakeID: UUID, destination: VaultDestination, promotionID: UUID = UUID(),
        lfsText: [String: Data] = [:], names: [String: String] = [:]
    ) throws -> VaultIntakeChange {
        let index = try validate(snapshot)
        let manifest = index.manifest
        if let receipt = index.receipts[intakeID] {
            return .init(snapshot: snapshot, intake: receipt, lfsSources: [:])
        }
        guard let intake = index.claims[intakeID], let initial = intake.sourceEntries.first else {
            throw ContentError("收件箱", "未找到已领取的原件，请先刷新云端版本。")
        }
        // A second *arrival* is distinct from retrying the same receipt. For
        // an already structured source, require both the exact original blob
        // and the old module's mapping in an independent consumed receipt.
        var priorModules = [VaultBlob: Set<UUID>]()
        for receipt in index.receipts.values {
            let mapped = Dictionary(
                grouping: receipt.entityMap.filter { $0.entityKind == "module" },
                by: \.sourceRelativePath)
            for entry in receipt.sourceEntries {
                guard let matches = mapped[entry.claimedRelativePath] else { continue }
                priorModules[entry.blob, default: []].formUnion(matches.map(\.entityId))
            }
        }
        var next = snapshot, occupied = VaultNames(snapshot)
        var mapping = [VaultIntakeMapping]()
        var sources = [String: VaultBlob]()
        func assign(_ item: VaultSourceEntry, _ id: UUID, _ kind: String) {
            mapping.append(.init(sourceRelativePath: item.claimedRelativePath, entityId: id, entityKind: kind))
        }

        func folder(_ parent: String, _ name: String, _ kind: String) throws -> (UUID, String) {
            let path = try occupied.next(parent + "/" + VaultNames.name(name), directory: true)
            let header = Header(title: (path as NSString).lastPathComponent)
            next.files[path + "/review.json"] = try objects.store(header.encoded())
            assign(initial, header.id, kind)
            return (header.id, path)
        }

        let lesson: (id: UUID, path: String)
        switch destination {
        case .lesson(let id):
            guard let item = index.entities[id], item.kind == "lesson" else { throw VaultWire.error("lesson") }
            lesson = (id, item.directory)
        case .newLesson(let unitID, let title):
            guard let item = index.entities[unitID], item.kind == "unit" else { throw VaultWire.error("unit") }
            lesson = try folder(item.directory, title, "lesson")
        case .newCourse(let course, let unit, let title):
            let (_, c) = try folder(manifest.contentRoot, course, "course")
            let (_, u) = try folder(c, unit, "unit")
            lesson = try folder(u, title, "lesson")
        }
        var registry = index.registries[lesson.id] ?? VaultRegistry(lessonId: lesson.id, attachments: [])
        var chosen = [String: String]()
        for item in intake.sourceEntries {
            let name = try VaultNames.name(
                names[item.originalPath] ?? (item.originalPath as NSString).lastPathComponent)
            let ext = (name as NSString).pathExtension.lowercased()
            guard ContentPath.attachmentTypes.contains(ext),
                ext == (item.originalPath as NSString).pathExtension.lowercased()
            else {
                throw ContentError(item.originalPath, "不支持这种原件类型，或重命名改变了扩展名。")
            }
            let path = try occupied.next(lesson.path + "/附件/" + name)
            chosen[item.originalPath] = String(path.dropFirst(lesson.path.count + 1))
        }

        for item in intake.sourceEntries {
            try Task.checkCancellation()
            guard let relative = chosen[item.originalPath] else { throw VaultWire.error("sourceEntries") }
            let path = lesson.path + "/" + relative
            let ext = (relative as NSString).pathExtension.lowercased()
            let text = ext == "md" || ext == "txt"
            let original = try objects.readChecked(item.blob, limit: budget.maxBlobBytes)
            let hash: String, length: Int64, storage: VaultStorage
            var contents: Data?
            if original.starts(with: "version https://git-lfs.github.com/spec/".utf8) {
                let pointer = try LFSPointer(data: original)
                guard manifest.assetMode == "git-lfs-hybrid", pointer.size > 0,
                    pointer.size <= budget.maxLFSObjectBytes
                else { throw CloudTransportError.capacity }
                hash = pointer.oid
                length = pointer.size
                storage = .lfs(hash)
                next.files[path] = item.blob
                if text, length <= budget.maxTextBytes, let fetched = lfsText[hash] {
                    guard fetched.count == length, Digest.of(fetched) == hash else {
                        throw CloudTransportError.invalidObject
                    }
                    try Catalog.validateAttachment(fetched, at: path)
                    contents = fetched
                }
            } else {
                try Catalog.validateAttachment(original, at: path)
                hash = Digest.of(original)
                length = item.byteLength
                if length > budget.gitAttachmentThreshold {
                    guard manifest.assetMode == "git-lfs-hybrid", length <= budget.maxLFSObjectBytes else {
                        throw CloudTransportError.capacity
                    }
                    sources[hash] = item.blob
                    storage = .lfs(hash)
                    next.files[path] = try objects.store(LFSPointer(oid: hash, size: length).data)
                } else {
                    storage = .git(item.gitBlobOid)
                    next.files[path] = item.blob
                }
                if text, length <= budget.maxTextBytes { contents = original }
            }
            let asset = VaultAttachment(
                attachmentId: UUID(), relativePath: relative, byteLength: length,
                mediaType: Self.mediaType(for: ext), sha256: hash, storage: storage)
            registry.attachments.append(asset)
            assign(item, asset.id, "attachment")

            let title = ((relative as NSString).lastPathComponent as NSString).deletingPathExtension
            let generatedName = ContentPath.ignored(title + ".md") ? title + " 文档.md" : title + ".md"
            let documentPath = try occupied.next(lesson.path + "/" + generatedName)
            let source: String
            if let contents {
                let body = try Self.rebasing(contents, entry: item, paths: chosen)
                if body.hasPrefix("<!-- module ") {
                    let parsed = try Markdown.parse(body, at: documentPath)
                    guard parsed.header.version == 1 else { throw ContentError(item.originalPath, "课程版本不受支持。") }
                    if parsed.header.isReadOnly && !contents.elementsEqual(body.utf8) {
                        throw ContentError(item.originalPath, "无法改写未知模块中的附件链接。")
                    }
                    if priorModules[item.blob]?.contains(parsed.id) == true {
                        guard !parsed.header.isReadOnly else {
                            throw ContentError(item.originalPath, "不能为未知模块改写身份。请保留原件并升级。")
                        }
                        let replacements = Dictionary(
                            uniqueKeysWithValues: ([parsed.id] + parsed.blocks.map(\.id)).map { ($0, UUID()) })
                        source = try String(decoding: VaultMarkup(parsed).reidentified(replacements), as: UTF8.self)
                    } else {
                        source = body
                    }
                } else {
                    guard !body.contains("<!-- module "), !body.contains("<!-- block ") else {
                        throw ContentError(item.originalPath, "身份标记不完整。请先检查原件。")
                    }
                    source = try Markdown.make(
                        header: Header(title: title, kind: "text", source: relative), blocks: [(UUID(), body)])
                }
            } else {
                source = try Markdown.make(
                    header: Header(title: title, kind: "attachment", source: relative),
                    blocks: [(UUID(), "[查看原件](\(Self.escapedLink(relative)))")])
            }
            let parsed = try Markdown.parse(source, at: documentPath)
            assign(item, parsed.id, "module")
            for block in parsed.blocks { assign(item, block.id, "block") }
            next.files[documentPath] = try objects.store(Data(source.utf8))
            next.files[intake.sourcePath(item, in: manifest)] = nil
        }
        let registryPath = index.registryPaths[lesson.id] ?? manifest.registryPath(lesson.id)
        next.files[registryPath] = try objects.store(registry.encoded())
        next.files[intake.path(in: manifest)] = nil
        let receipt = VaultIntake(
            vaultId: manifest.vaultId, intakeId: intake.id, status: "consumed",
            sourceCommit: intake.sourceCommit, sourceEntries: intake.sourceEntries,
            promotionId: promotionID, entityMap: mapping, additional: intake.additional)
        next.files[receipt.path(in: manifest)] = try objects.store(receipt.encoded())
        let validated = try validate(next)
        next = try updatingAttributes(next, index: validated)
        _ = try validate(next)
        return .init(snapshot: next, intake: receipt, lfsSources: sources)
    }

    static func escapedLink(_ path: String) -> String {
        path.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }

    /// A raw document may reference only a file explicitly in THIS intake.
    /// Never resolve a URL against a local staging folder or the user's disk.
    private static func rebasing(_ data: Data, entry: VaultSourceEntry, paths: [String: String]) throws -> String {
        guard let source = String(data: data, encoding: .utf8) else { throw VaultWire.error("UTF-8") }
        let parent = (entry.originalPath as NSString).deletingLastPathComponent
        let output = NSMutableString(string: source)
        for range in try Markdown.localTargets(in: source).reversed() {
            guard var name = (source as NSString).substring(with: range).removingPercentEncoding else {
                throw VaultWire.error("Markdown")
            }
            if name.hasPrefix("./") { name.removeFirst(2) }
            try ContentPath.validate(name)
            let original = parent + "/" + name
            guard original != entry.originalPath, let relative = paths[original] else {
                throw ContentError(entry.originalPath, "请同时领取正文引用的原件。不会读取未选择的其他文件。")
            }
            output.replaceCharacters(in: range, with: escapedLink(relative))
        }
        return output as String
    }

    static func mediaType(for ext: String) -> String {
        [
            "pdf": "application/pdf", "jpeg": "image/jpeg", "jpg": "image/jpeg", "png": "image/png",
            "gif": "image/gif", "tiff": "image/tiff", "tif": "image/tiff", "heif": "image/heif",
            "heic": "image/heic",
            "webp": "image/webp", "md": "text/markdown", "txt": "text/plain", "wav": "audio/wav",
            "mp3": "audio/mpeg",
            "m4a": "audio/mp4", "aac": "audio/aac", "caf": "audio/x-caf",
        ][ext.lowercased()] ?? "application/octet-stream"
    }
}

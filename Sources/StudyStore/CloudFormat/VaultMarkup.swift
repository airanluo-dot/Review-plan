import Foundation
import StudyCore

/// A conflict is a merge outcome, not a parser error. Invalid input and object
/// store faults must abort the candidate rather than be offered as a choice.
struct VaultOverlap: Error {
    let reason: String
    var path: String?
    var entity: UUID?
    let needsHistory: Bool

    init(_ reason: String, path: String? = nil, entity: UUID? = nil, needsHistory: Bool = false) {
        self.reason = reason
        self.path = path
        self.entity = entity
        self.needsHistory = needsHistory
    }
}

func vaultChoose<T: Equatable>(_ base: T, _ local: T, _ remote: T, reason: String, preferred: VaultChoice? = nil)
    throws -> T
{
    if local == remote || local == base { return remote }
    if remote == base { return local }
    if let preferred, preferred != .both { return preferred == .local ? local : remote }
    throw VaultOverlap(reason)
}

extension VaultFormat {
    /// Unknown fields are indivisible. A simultaneous change to an extension
    /// object is a conflict, never a guessed recursive patch to its internals.
    func combiningFields(
        _ base: VaultFields, _ local: VaultFields, _ remote: VaultFields, preferred: VaultChoice? = nil
    ) throws -> VaultFields {
        var result = VaultFields()
        for key in Set(base.keys).union(local.keys).union(remote.keys) {
            let names = [base, local, remote].compactMap { fields in
                fields.index(forKey: key).map { fields[$0].key }
            }
            if names.contains(where: { !$0.utf8.elementsEqual(key.utf8) }) {
                guard let preferred, preferred != .both else { throw VaultOverlap("两端的扩展字段名称规范化后重名。") }
                let chosen = preferred == .local ? local : remote
                if let position = chosen.index(forKey: key) {
                    result[chosen[position].key] = chosen[position].value
                }
                continue
            }
            result[key] = try vaultChoose(
                base[key], local[key], remote[key], reason: "双方修改了同一字段。", preferred: preferred)
        }
        return result
    }

    func mergingRecord(_ base: VaultBlob?, _ local: VaultBlob, _ remote: VaultBlob, preferred: VaultChoice? = nil)
        throws -> VaultBlob
    {
        if local == remote || local == base { return remote }
        if remote == base { return local }
        func decode(_ ref: VaultBlob) throws -> VaultFields {
            try VaultWire.fields(objects.readChecked(ref, limit: budget.maxTextBytes))
        }
        let b = try base.map(decode) ?? [:]
        let l = try decode(local), r = try decode(remote)
        let combined = try combiningFields(b, l, r, preferred: preferred)
        if VaultValue.object(combined) == .object(r) { return remote }
        if VaultValue.object(combined) == .object(l) { return local }
        return try objects.store(VaultWire.encode(combined))
    }

    func mergingDocument(
        _ base: VaultBlob?, _ local: VaultBlob, _ remote: VaultBlob, path: String, preferred: VaultChoice? = nil
    ) throws -> VaultBlob {
        if local == remote || local == base { return remote }
        if remote == base { return local }
        guard let base else { throw VaultOverlap("两份同编号文档没有可用的共同版本。") }
        let b = try VaultMarkup(readDocument(base, path: path))
        let l = try VaultMarkup(readDocument(local, path: path))
        let r = try VaultMarkup(readDocument(remote, path: path))
        guard !b.readOnly, !l.readOnly, !r.readOnly else { throw VaultOverlap("未知模块有两份改动，已保留原文。") }
        let header: Data
        if l.header == b.header || l.header == r.header {
            header = r.header
        } else if r.header == b.header {
            header = l.header
        } else {
            let fields = try combiningFields(b.metadata, l.metadata, r.metadata, preferred: preferred)
            let end = try vaultChoose(
                b.separator, l.separator, r.separator, reason: "模块头的分隔格式有两种改动。", preferred: preferred)
            header = Data("<!-- module ".utf8) + (try VaultWire.encode(fields)) + Data(" -->".utf8) + end
        }
        var blocks = [UUID: Data]()
        for id in Set(b.order).union(l.order).union(r.order) {
            try Task.checkCancellation()
            blocks[id] = try vaultChoose(
                b.chunks[id], l.chunks[id], r.chunks[id],
                reason: "同一内容块被双方改写，或一方已删除。", preferred: preferred)
        }
        let order = try VaultMarkup.order(base: b.order, local: l.order, remote: r.order, live: Set(blocks.keys))
        guard !order.isEmpty else { throw VaultOverlap("合并后会删除文档中的所有内容块。") }
        var result = header
        for id in order {
            if result.last != 10 && result.last != 13 { result.append(10) }
            guard let chunk = blocks[id] else { throw CloudTransportError.invalidObject }
            guard Int64(result.count) + Int64(chunk.count) <= budget.maxTextBytes else {
                throw CloudTransportError.capacity
            }
            result.append(chunk)
        }
        let ref = try objects.store(result)
        let document = try readDocument(ref, path: path)
        guard document.blocks.map(\.id) == order, document.id == b.id else {
            throw VaultOverlap("合并后的模块或内容块身份发生变化。")
        }
        return ref
    }
}

/// Markdown.parse identifies the real markers, including fenced examples and
/// CRLF input. Preserve each complete marker and body as a byte slice. Line
/// numbers only identify slices inside one version, never across versions.
struct VaultMarkup {
    let id: UUID
    let readOnly: Bool
    let header: Data
    let metadata: VaultFields
    let separator: Data
    let order: [UUID]
    let chunks: [UUID: Data]

    private static func scan(_ module: StudyModule, collecting: Bool) throws -> [(Int, Int)] {
        let source = module.source as NSString
        var result = [(Int, Int)]()
        var match = 0
        var offset = 0
        var line = 1
        while offset < source.length, match <= module.blocks.count {
            var end = 0, contentEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            let expected = match == 0 ? 1 : module.blocks[match - 1].line - 1
            if line == expected {
                let text = source.substring(with: NSRange(location: offset, length: contentEnd - offset))
                let marker = text.trimmingCharacters(in: .whitespaces)
                let label = match == 0 ? "<!-- module " : "<!-- block "
                guard marker.hasPrefix(label), marker.hasSuffix(" -->") else { throw VaultWire.error("module") }
                try VaultWire.checkedJSON(Data(marker.dropFirst(label.count).dropLast(4).utf8))
                if collecting { result.append((offset, contentEnd)) }
                match += 1
            }
            line += 1
            offset = end
        }
        guard match == module.blocks.count + 1 else { throw VaultWire.error("block") }
        return result
    }

    static func verifyMarkers(in module: StudyModule) throws { _ = try scan(module, collecting: false) }

    init(_ module: StudyModule) throws {
        let markers = try Self.scan(module, collecting: true)
        guard markers.count > 1 else { throw VaultWire.error("block") }
        let source = module.source as NSString
        id = module.id
        readOnly = module.header.isReadOnly
        order = module.blocks.map(\.id)
        header = Data(source.substring(to: markers[1].0).utf8)
        let first = source.substring(to: markers[0].1).trimmingCharacters(in: .whitespaces)
        metadata = try VaultWire.fields(Data(first.dropFirst("<!-- module ".count).dropLast(4).utf8))
        separator = Data(
            source.substring(with: NSRange(location: markers[0].1, length: markers[1].0 - markers[0].1)).utf8)
        var parts = [UUID: Data]()
        for (i, block) in module.blocks.enumerated() {
            let begin = markers[i + 1].0
            let end = (i + 2 < markers.count) ? markers[i + 2].0 : source.length
            parts[block.id] = Data(source.substring(with: NSRange(location: begin, length: end - begin)).utf8)
        }
        chunks = parts
    }

    /// Use a surviving base block as the insertion anchor. Independent inserts
    /// in the same gap are ordered by remote then local, preserving each input.
    /// Reject contradictory moves instead of losing or duplicating a block.
    static func order(base: [UUID], local: [UUID], remote: [UUID], live: Set<UUID>) throws -> [UUID] {
        let initial = Set(base)
        let retained = initial.intersection(live)
        let old = base.filter(retained.contains)
        let l = local.filter(retained.contains), r = remote.filter(retained.contains)
        let skeleton = try vaultChoose(old, l, r, reason: "内容块在两端被移到了不同的位置。")
        var anchors = [UUID: [UUID]]()
        var added = Set<UUID>()
        var head = [UUID]()
        for list in [remote, local] {
            var previous: UUID?
            for id in list where live.contains(id) {
                if initial.contains(id) { previous = id; continue }
                if !added.insert(id).inserted {
                    guard (previous.map { anchors[$0]?.contains(id) == true } ?? head.contains(id)) else {
                        throw VaultOverlap("新增块的顺序不一致。")
                    }
                    continue
                }
                if let previous { anchors[previous, default: []].append(id) } else { head.append(id) }
            }
        }
        var combined = head
        for id in skeleton {
            combined.append(id)
            combined.append(contentsOf: anchors[id] ?? [])
        }
        guard combined.count == live.count, Set(combined) == live else { throw VaultOverlap("无法确认合并后的块顺序。") }
        return combined
    }
}

extension VaultMarkup {
    /// Create an independent, editable copy. Rewrite only identity keys in
    /// known markers. Preserve every other marker field, literal example,
    /// separator sequence and body byte, including CRLF and Unicode newlines.
    func reidentified(_ replacements: [UUID: UUID]) throws -> Data {
        guard !readOnly, let newID = replacements[id] else { throw VaultWire.error("module") }
        var metadata = metadata
        metadata["id"] = .uuid(newID)
        var bytes = Data("<!-- module ".utf8) + (try VaultWire.encode(metadata)) + Data(" -->".utf8) + separator
        for block in order {
            guard let chunk = chunks[block], let fresh = replacements[block] else { throw VaultWire.error("block") }
            let first = String(decoding: chunk, as: UTF8.self).prefix(while: { !$0.isNewline })
            let marker = first.trimmingCharacters(in: .whitespaces)
            guard first.utf8.count < chunk.count, marker.hasPrefix("<!-- block "), marker.hasSuffix(" -->")
            else { throw VaultWire.error("block") }
            var payload = try VaultWire.fields(Data(marker.dropFirst("<!-- block ".count).dropLast(4).utf8))
            payload["id"] = .uuid(fresh)
            bytes.append(contentsOf: "<!-- block ".utf8)
            bytes.append(try VaultWire.encode(payload))
            bytes.append(contentsOf: " -->".utf8)
            bytes.append(contentsOf: chunk.dropFirst(first.utf8.count))
            guard bytes.count <= ContentPath.maxText else { throw CloudTransportError.capacity }
        }
        return bytes
    }
}

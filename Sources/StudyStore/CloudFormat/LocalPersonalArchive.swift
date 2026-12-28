import Foundation
import StudyCore

/// Local-only extensions are attached to the original semantic owner. Never
/// place them in ProgressEntry, ReadingPosition, or another wire-visible type.
/// When a new record can no longer be reattached, fail before any disk write.
enum PersonalFieldOwner: Sendable, Hashable {
    case entry(UUID), position(UUID), boardCopy(UUID), trash(UUID), source(String), sourceFile(String, String)
}

private struct ArchiveName: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private protocol LocalFields: Codable {
    static var names: Set<String> { get }
}

extension ProgressEntry: LocalFields {
    fileprivate static let names: Set<String> = ["favorite", "mastery", "note"]
}

extension ReadingPosition: LocalFields {
    fileprivate static let names: Set<String> = ["lesson", "module", "block", "canvas", "anchor", "fraction"]
}

extension BoardCopy: LocalFields {
    fileprivate static let names: Set<String> = ["id", "lesson", "saved", "data"]
}

extension TrashEntry: LocalFields {
    fileprivate static let names: Set<String> = ["id", "lesson", "title", "date", "directory", "files", "archive"]
}

extension FileVersion: LocalFields {
    fileprivate static let names: Set<String> = ["path", "digest"]
}

private struct LocalSource: LocalFields {
    static let names: Set<String> = ["revision", "entries"]
    let revision: String
    let entries: [String: LocalRecord<FileVersion>]
}

private struct LocalRecord<Value: LocalFields>: Codable {
    let value: Value
    let fields: VaultFields

    init(_ value: Value, fields: VaultFields) {
        self.value = value
        self.fields = fields
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: ArchiveName.self)
        var extras = VaultFields()
        for key in box.allKeys where !Value.names.contains(key.stringValue) {
            let field = try box.decode(VaultValue.self, forKey: key)
            if ["version", "schemaVersion"].contains(key.stringValue)
                || (key.stringValue == "requiredFeatures" && field != .array([]))
            {
                throw ContentError("personal.json", "有记录需要新版本或未支持的功能。已保留原文件，请升级 ReviewPlan。")
            }
            extras[key.stringValue] = field
        }
        if Value.self == TrashEntry.self {
            let key = ArchiveName(stringValue: "archive")
            if box.contains(key), try !box.decodeNil(forKey: key) {
                try checkArchiveFields(box.superDecoder(forKey: key))
            }
        }
        fields = extras
        value = try Value(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        try value.encode(to: encoder)
        guard !fields.isEmpty else { return }
        var box = encoder.container(keyedBy: ArchiveName.self)
        for (name, field) in fields {
            guard !Value.names.contains(name) else { throw VaultWire.error("personal.json") }
            try box.encode(field, forKey: ArchiveName(stringValue: name))
        }
    }
}

/// The nested receipt is a contract about which exact original may be
/// restored. Unlike an opaque annotation, a new field here might be a
/// restriction. Never discard such a field through synthesized Decodable.
private func checkArchiveFields(_ decoder: Decoder) throws {
    typealias Box = KeyedDecodingContainer<ArchiveName>
    func checked(_ decoder: Decoder, _ names: Set<String>) throws -> Box {
        let container = try decoder.container(keyedBy: ArchiveName.self)
        guard container.allKeys.allSatisfy({ names.contains($0.stringValue) }) else {
            throw ContentError("personal.json", "回收记录含有无法完整保留的新字段，已停止写入。请升级后再试。")
        }
        return container
    }
    func nested(_ box: Box, _ key: String, _ names: Set<String>) throws {
        let name = ArchiveName(stringValue: key)
        guard box.contains(name), try !box.decodeNil(forKey: name) else { return }
        _ = try checked(box.superDecoder(forKey: name), names)
    }
    let receipt = try checked(
        decoder,
        [
            "version", "kind", "parent", "subject", "file", "originals", "links", "remote", "undated",
            "dependencies",
        ])
    try nested(receipt, "remote", ["namespace", "commit"])
    let members: [String: Set<String>] = [
        "originals": ["path", "lesson", "item", "blob", "time", "pendingStorageChoice"],
        "links": ["module", "path", "cleaned"],
        "dependencies": ["id", "relativePath"],
    ]
    for (key, names) in members {
        let name = ArchiveName(stringValue: key)
        guard receipt.contains(name), try !receipt.decodeNil(forKey: name) else { continue }
        var values = try receipt.nestedUnkeyedContainer(forKey: name)
        while !values.isAtEnd {
            let member = try checked(values.superDecoder(), names)
            if key == "originals" {
                // VaultAttachment retains its own optional fields.
                try nested(member, "blob", ["oid", "size"])
                try nested(member, "time", ["seconds", "nanos"])
            }
        }
    }
}

/// Native Swift UUID dictionaries are alternating key/value arrays. Older
/// manually migrated archives may use a UUID-keyed object instead. Both forms
/// must detect duplicate IDs, including aliases that differ only by case.
private struct PersonalUUIDMap<Value: Codable>: Codable {
    let values: [UUID: Value]
    init(_ values: [UUID: Value]) { self.values = values }

    init(from decoder: Decoder) throws {
        var items = [UUID: Value]()
        let collision = ContentError("personal.json", "个人记录中有重复或无效的 UUID，未覆盖原文件。")
        if var pairs = try? decoder.unkeyedContainer() {
            while !pairs.isAtEnd {
                let id = try pairs.decode(UUID.self)
                guard !pairs.isAtEnd, items[id] == nil else { throw collision }
                items[id] = try pairs.decode(Value.self)
            }
        } else {
            let object = try decoder.container(keyedBy: ArchiveName.self)
            for key in object.allKeys {
                guard let id = UUID(uuidString: key.stringValue), items[id] == nil else { throw collision }
                items[id] = try object.decode(Value.self, forKey: key)
            }
        }
        values = items
    }

    func encode(to encoder: Encoder) throws {
        var pairs = encoder.unkeyedContainer()
        let sorted = values.map { ($0.key.uuidString, $0.value) }.sorted { $0.0 < $1.0 }
        for (id, value) in sorted {
            try pairs.encode(id)
            try pairs.encode(value)
        }
    }
}

extension Personal {
    private enum Field: String, CodingKey, CaseIterable {
        case version, entries, boards, positions, recent, trash, sources, imports, roles, alternatives, eventTimes
        case detachedAttachmentTimes, reviewEvents
    }

    mutating func readLocalArchive(_ decoder: Decoder) throws {
        let typed = try decoder.container(keyedBy: Field.self)
        let schema = try typed.decode(Int.self, forKey: .version)
        guard schema == 0 || schema == 1 else {
            throw ContentError("personal.json", "个人数据版本过新。原文件已保留，请升级 ReviewPlan。")
        }
        let permitted = schema == 0 ? ["version", "entries"] : Field.allCases.map(\.rawValue)
        guard
            try decoder.container(keyedBy: ArchiveName.self).allKeys.allSatisfy({
                permitted.contains($0.stringValue)
            })
        else { throw ContentError("personal.json", "存在未知的私人数据顶层字段，已停止写入以保留原文。") }

        let progress = try typed.decode(PersonalUUIDMap<LocalRecord<ProgressEntry>>.self, forKey: .entries)
        for (id, item) in progress.values {
            entries[id] = item.value
            retain(item.fields, at: .entry(id))
        }
        // Native v0 only held entries. The application journals the original
        // bytes before the first actual edit. Opening an old record never writes.
        guard schema == 1 else { return }
        boards = try typed.decode(PersonalUUIDMap<Data>.self, forKey: .boards).values
        let hints = try typed.decode(PersonalUUIDMap<LocalRecord<ReadingPosition>>.self, forKey: .positions)
        for (id, item) in hints.values {
            guard item.value.lesson == id, item.value.fraction.map({ (0...1).contains($0) }) ?? true else {
                throw ContentError("personal.json", "续读记录的课次或位置无效，已保留原文件。")
            }
            positions[id] = item.value
            retain(item.fields, at: .position(id))
        }
        recent = try typed.decode([UUID].self, forKey: .recent)
        roles = try typed.decodeIfPresent(PersonalUUIDMap<String>.self, forKey: .roles)?.values
        if let events = try typed.decodeIfPresent([VaultReviewEvent].self, forKey: .reviewEvents) {
            try mergeReviewEvents(events)
        }
        imports = try typed.decode([String: [UUID]].self, forKey: .imports)
        eventTimes = try typed.decodeIfPresent([String: Date].self, forKey: .eventTimes)
        eventTimes = try portableTimeKeys()
        detachedAttachmentTimes = try typed.decodeIfPresent(
            PersonalUUIDMap<Date>.self, forKey: .detachedAttachmentTimes)?.values
        guard detachedAttachmentTimes?.values.allSatisfy(EventClock.valid) ?? true else {
            throw ContentError("personal.json", "未恢复附件的个人时间无效，未改写原文件。")
        }
        if let records = try typed.decodeIfPresent([LocalRecord<BoardCopy>].self, forKey: .alternatives) {
            var seen = Set<UUID>()
            for record in records {
                guard reviewEvents[record.value.id] == nil, seen.insert(record.value.id).inserted,
                    EventClock.valid(record.value.saved)
                else {
                    throw ContentError("personal.json", "白板副本编号重复或日期无效，已保留原文件。")
                }
                retain(record.fields, at: .boardCopy(record.value.id))
            }
            alternatives = records.map(\.value)
        }
        var seen = Set<UUID>()
        for record in try typed.decode([LocalRecord<TrashEntry>].self, forKey: .trash) {
            let item = record.value
            guard seen.insert(item.id).inserted, EventClock.valid(item.date) else {
                throw ContentError("personal.json", "回收站的身份或时间无效。")
            }
            try item.validateArchive()
            trash.append(item)
            retain(record.fields, at: .trash(item.id))
        }
        let prior = try typed.decode([String: LocalRecord<LocalSource>].self, forKey: .sources)
        for (source, record) in prior {
            let local = record.value
            sources[source] = .init(revision: local.revision, entries: local.entries.mapValues(\.value))
            retain(record.fields, at: .source(source))
            for (id, file) in local.entries where !file.fields.isEmpty {
                retain(file.fields, at: .sourceFile(source, id))
            }
        }
    }

    private mutating func retain(_ fields: VaultFields, at owner: PersonalFieldOwner) {
        if !fields.isEmpty { localExtensions[owner] = fields }
    }

    func writeLocalArchive(_ encoder: Encoder) throws {
        var remaining = localExtensions
        func pack<T: LocalFields>(_ value: T, _ key: PersonalFieldOwner) -> LocalRecord<T> {
            LocalRecord(value, fields: remaining.removeValue(forKey: key) ?? [:])
        }
        var typed = encoder.container(keyedBy: Field.self)
        try typed.encode(version, forKey: .version)
        var progress = [UUID: LocalRecord<ProgressEntry>]()
        for (id, entry) in entries { progress[id] = pack(entry, .entry(id)) }
        try typed.encode(PersonalUUIDMap(progress), forKey: .entries)
        try typed.encode(PersonalUUIDMap(boards), forKey: .boards)
        var hints = [UUID: LocalRecord<ReadingPosition>]()
        for (id, item) in positions { hints[id] = pack(item, .position(id)) }
        try typed.encode(PersonalUUIDMap(hints), forKey: .positions)
        try typed.encode(recent, forKey: .recent)
        try typed.encode(imports, forKey: .imports)
        try typed.encodeIfPresent(roles.map(PersonalUUIDMap.init), forKey: .roles)
        if !reviewEvents.isEmpty {
            try typed.encode(
                reviewEvents.values.sorted { $0.id.uuidString < $1.id.uuidString }, forKey: .reviewEvents)
        }
        try typed.encodeIfPresent(portableTimeKeys(), forKey: .eventTimes)
        try typed.encodeIfPresent(
            detachedAttachmentTimes.map(PersonalUUIDMap.init), forKey: .detachedAttachmentTimes)
        try typed.encodeIfPresent(alternatives?.map { pack($0, .boardCopy($0.id)) }, forKey: .alternatives)
        try typed.encode(trash.map { pack($0, .trash($0.id)) }, forKey: .trash)
        var baselines = [String: LocalRecord<LocalSource>]()
        for (source, value) in sources {
            var files = [String: LocalRecord<FileVersion>]()
            for (id, version) in value.entries { files[id] = pack(version, .sourceFile(source, id)) }
            baselines[source] = pack(.init(revision: value.revision, entries: files), .source(source))
        }
        try typed.encode(baselines, forKey: .sources)
        guard remaining.isEmpty else {
            throw ContentError("personal.json", "此操作会移除含有未知扩展的记录，无法完整保留。请升级后重试，原文件未变。")
        }
    }
}

import Foundation
import StudyCore

/// These members live outside both content/ and personal.json. Older apps can
/// still open courses and old profiles. No cloud projection accepts this prefix.
struct LearningArchive: Sendable {
    static let directory = "private/learning/"
    static let manifest = directory + "index.json"

    private struct Index: Codable {
        let version: Int
        let revision: UUID
        let files: [String: String]
        /// Optional for earlier archives with histories inline. Counts are
        /// total record counts, including any inline word and card prefixes.
        let historyCounts: [String: Int]?
        let classroomFormat: Int?
    }

    private enum Section: String, CaseIterable {
        case math, english, academics, classroom, cards, media
        var path: String { LearningArchive.directory + rawValue + ".json" }
    }

    /// The ordinal locates a page only. The UUID inside each value is its
    /// identity. Splitting on append bounds the size of journal preimages.
    private enum History: String, CaseIterable {
        case words = "english-words"
        case attempts = "english-attempts"
        case focus = "academic-focus"
        case cards = "private-cards"

        static let capacity = 256
        static let maxPages = 4_096
        var inline: Int { self == .cards || self == .words ? Self.capacity : 0 }
        var owner: Section {
            switch self {
            case .words, .attempts: .english
            case .focus: .academics
            case .cards: .cards
            }
        }
        var prefix: String { LearningArchive.directory + rawValue + "/" }
        func path(_ number: Int) -> String { prefix + String(number) + ".json" }
        func accepts(_ value: String) -> Bool {
            guard value.hasPrefix(prefix), value.hasSuffix(".json"),
                let page = Int(value.dropFirst(prefix.count).dropLast(5)),
                (0..<Self.maxPages).contains(page)
            else { return false }
            return value == path(page)
        }
        func pages(_ count: Int) -> Range<Int> {
            0..<((max(0, count - inline) + Self.capacity - 1) / Self.capacity)
        }
        func range(_ number: Int, count: Int) -> Range<Int> {
            let start = inline + number * Self.capacity
            return start..<min(count, start + Self.capacity)
        }
    }

    private(set) var revision: UUID?
    private(set) var files = Files()
    private(set) var records = LearningRecords()
    private(set) var identifiers = Set<UUID>()
    private var stamps = [String: Stamp]()
    private var checksums = [String: String]()
    private var counts = [String: Int]()
    private var classroomIndex: ClassroomIndex?
    static var invalid: ContentError {
        ContentError("私人学习记录", "文件缺失、版本不兼容或完整性检查失败。原记录已保留，请检查私人备份。")
    }

    static func validPath(_ path: String) -> Bool {
        path == manifest || Section.allCases.contains { $0.path == path }
            || History.allCases.contains { $0.accepts(path) } || ClassroomIndex.accepts(path)
            || LearningMedia.validPath(path)
    }

    /// Re-encode into sorted JSON to detect fields silently ignored by synthesized
    /// Decodable. The fallback accepts differences in whitespace/JSON object order.
    static func read<Value: Codable>(_ bytes: Data, as: Value.Type) throws -> Value {
        guard bytes.count <= ContentPath.maxFile else { throw invalid }
        try VaultWire.checkedJSON(bytes, maximumValues: bytes.count)
        let decoder = JSONDecoder()
        let value = try decoder.decode(Value.self, from: bytes)
        let canonical = try VaultWire.encode(value)
        if bytes != canonical {
            guard
                try decoder.decode(VaultValue.self, from: bytes) == decoder.decode(VaultValue.self, from: canonical)
            else { throw invalid }
        }
        return value
    }

    static func decode(_ files: Files, caching previous: Self? = nil) throws -> Self {
        guard !files.isEmpty else { return Self() }
        guard let raw = files[manifest] else { throw invalid }
        let index = try read(raw, as: Index.self)
        let counts = index.historyCounts ?? [:]
        let names = Set(index.files.keys)
        var required = names.intersection(Section.allCases.map(\.path))
        guard index.version == 1, !required.isEmpty else { throw invalid }
        for (key, count) in counts {
            guard let group = History(rawValue: key), required.contains(group.owner.path),
                count > group.inline, count <= group.inline + History.maxPages * History.capacity
            else { throw invalid }
            for page in group.pages(count) { required.insert(group.path(page)) }
        }
        var roster: ClassroomIndex?
        if let version = index.classroomFormat {
            let path = Section.classroom.path
            guard version == 1, required.contains(path), let data = files[path] else { throw invalid }
            let list: ClassroomIndex
            if previous?.files[path] == data, let saved = previous?.classroomIndex {
                list = saved
            } else {
                list = try read(data, as: ClassroomIndex.self)
            }
            required.formUnion(try list.paths())
            roster = list
        }
        guard required == names, names.union([manifest]) == Set(files.keys) else { throw invalid }
        var total = raw.count
        for (path, digest) in index.files {
            try Task.checkCancellation()
            guard let bytes = files[path], bytes.count <= ContentPath.maxFile else { throw invalid }
            total += bytes.count
            guard total <= ContentPath.maxTotal else { throw invalid }
            if previous?.files[path] == bytes, previous?.checksums[path] == digest { continue }
            guard Digest.of(bytes) == digest else { throw invalid }
        }
        var result = Self()
        result.revision = index.revision
        result.files = files
        result.counts = counts
        result.classroomIndex = roster
        result.checksums = index.files
        for section in Section.allCases {
            try Task.checkCancellation()
            let path = section.path
            guard let bytes = files[path] else { continue }
            let cached = previous?.files[path] == bytes ? previous : nil
            switch section {
            case .math: result.records.math = try cached?.records.math ?? read(bytes, as: MathRecord.self)
            case .english:
                var value = try cached?.records.english ?? read(bytes, as: EnglishRecord.self)
                if cached?.counts[History.words.rawValue] != nil {
                    value.words = Array(value.words.prefix(History.words.inline))
                }
                value.words = try result.readHistory(
                    .words, inline: value.words, previous: previous, key: \.english.words)
                if cached?.counts[History.attempts.rawValue] != nil { value.attempts = [] }
                value.attempts = try result.readHistory(
                    .attempts, inline: value.attempts, previous: previous, key: \.english.attempts)
                result.records.english = value
            case .academics:
                var value = try cached?.records.academics ?? read(bytes, as: AcademicRecord.self)
                if cached?.counts[History.focus.rawValue] != nil { value.focus = [] }
                value.focus = try result.readHistory(
                    .focus, inline: value.focus, previous: previous, key: \.academics.focus)
                result.records.academics = value
            case .cards:
                var cards = try cached?.records.cards ?? read(bytes, as: [StudyCard].self)
                if cached?.counts[History.cards.rawValue] != nil {
                    cards = Array(cards.prefix(History.cards.inline))
                }
                result.records.cards = try result.readHistory(
                    .cards, inline: cards, previous: previous, key: \.cards)
            case .classroom:
                if let roster {
                    if let cached, try roster.paths().allSatisfy({ files[$0] == cached.files[$0] }) {
                        result.records.classroom = cached.records.classroom
                    } else {
                        result.records.classroom = try roster.read(from: files, previous: previous)
                    }
                } else {
                    result.records.classroom = try read(bytes, as: ClassroomRecord.self)
                }
            case .media: result.records.media = try cached?.records.media ?? read(bytes, as: [LearningMedia].self)
            }
        }
        result.identifiers = try result.records.validate(comparedTo: previous?.records)
        return result
    }

    private func readHistory<Item: Codable & Equatable>(
        _ group: History, inline: [Item], previous: Self?, key: KeyPath<LearningRecords, [Item]>
    ) throws -> [Item] {
        guard let count = counts[group.rawValue] else { return inline }
        guard inline.count == group.inline else { throw Self.invalid }
        let prior = previous?.records[keyPath: key] ?? []
        let priorCount = previous?.counts[group.rawValue] ?? 0
        let pages = group.pages(count)
        if priorCount == count, prior.starts(with: inline),
            pages.allSatisfy({ files[group.path($0)] == previous?.files[group.path($0)] })
        {
            return prior
        }
        var result = inline
        // Reserve only as verified page lengths accrue. A count in a corrupt
        // manifest must not trigger an enormous allocation before validation.
        for page in pages {
            try Task.checkCancellation()
            let path = group.path(page)
            let range = group.range(page, count: count)
            guard let bytes = files[path] else { throw Self.invalid }
            if priorCount >= range.upperBound, previous?.files[path] == bytes,
                group.range(page, count: priorCount) == range
            {
                result.append(contentsOf: prior[range])
            } else {
                let decoded = try Self.read(bytes, as: [Item].self)
                guard decoded.count == range.count else { throw Self.invalid }
                result.append(contentsOf: decoded)
            }
        }
        return result
    }

    static func load(home: URL, previous: Self?) throws -> Self {
        let base = home.appendingPathComponent("learning", isDirectory: true)
        guard FileManager.default.fileExists(atPath: base.path) else { return Self() }
        try FileTree.directory(base)
        var stamps = [String: Stamp]()
        var bytes = Files()
        var total = 0
        func readFile(_ path: String) throws {
            try Task.checkCancellation()
            let url = try FileTree.target(String(path.dropFirst(8)), root: home)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let stamp = try Stamp.inspect(url)
            guard stamp.size > 0, stamp.size <= ContentPath.maxFile else { throw invalid }
            total += stamp.size
            guard total <= ContentPath.maxTotal else { throw invalid }
            stamps[path] = stamp
            if previous?.stamps[path] == stamp, let data = previous?.files[path] {
                bytes[path] = data
            } else {
                bytes[path] = try FileTree.bytes(
                    url, matching: stamp, limit: ContentPath.maxFile, cancellable: true)
            }
        }
        for path in [manifest] + Section.allCases.map(\.path) { try readFile(path) }
        // Enumerating the local page directories, rather than trusting paths
        // from JSON, catches unlisted pages and a missing manifest on reopen.
        for group in History.allCases {
            let url = home.appendingPathComponent("learning").appendingPathComponent(group.rawValue)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            try FileTree.directory(url)
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0 != ".DS_Store" }
            guard names.count <= History.maxPages else { throw invalid }
            for name in names {
                let path = group.prefix + name
                guard group.accepts(path) else { throw invalid }
                try readFile(path)
                guard bytes[path] != nil else { throw invalid }
            }
        }
        try ClassroomIndex.enumerate(at: base) { path in
            try readFile(path)
            guard bytes[path] != nil else { throw invalid }
        }
        if let previous, previous.files == bytes {
            var same = previous
            same.stamps = stamps
            return same
        }
        var next = try decode(bytes, caching: previous)
        next.stamps = stamps
        return next
    }

    /// Concurrency is per domain, including every page of that domain.
    /// A metadata edit cannot silently replace another window's latest attempt.
    func applying(_ proposed: LearningRecords, comparedTo base: Self) throws -> Self {
        var updated = files
        var merged = records
        var nextCounts = counts
        var hashes = checksums
        var classroomFormat: Int? = classroomIndex == nil ? nil : 1

        func put<Value: Encodable>(_ value: Value, at path: String) throws {
            try Task.checkCancellation()
            let bytes: Data
            do { bytes = try VaultWire.encode(value) } catch is EncodingError {
                throw ContentError("学习记录", "请检查数值、日期和字段格式。无法保存无穷大或无效数值。")
            }
            guard bytes.count <= ContentPath.maxFile else {
                throw ContentError("学习记录", "这部分记录已超过 128 MiB，原记录未改写。")
            }
            updated[path] = bytes
            hashes[path] = Digest.of(bytes)
        }

        func writeHistory<Item: Codable & Equatable>(
            _ group: History, _ key: KeyPath<LearningRecords, [Item]>
        ) throws {
            let values = proposed[keyPath: key], prior = records[keyPath: key]
            guard values.count <= group.inline + History.maxPages * History.capacity else {
                throw ContentError("学习记录", "历史记录已超过分页上限，原记录未改写。")
            }
            let previousCount = counts[group.rawValue] ?? 0
            // Appending an attempt normally shares the same vocabulary buffer.
            // Avoid walking every word or essay while recording one answer.
            if previousCount == values.count, values == prior { return }
            let previousPages = group.pages(previousCount)
            let pages = group.pages(values.count)
            nextCounts[group.rawValue] = pages.isEmpty ? nil : values.count
            for page in previousPages where !pages.contains(page) {
                let path = group.path(page)
                updated[path] = nil
                hashes[path] = nil
            }
            for page in pages {
                try Task.checkCancellation()
                let range = group.range(page, count: values.count)
                if previousCount >= range.upperBound, group.range(page, count: previousCount) == range,
                    prior[range].elementsEqual(values[range])
                {
                    continue
                }
                try put(Array(values[range]), at: group.path(page))
            }
        }

        for section in Section.allCases {
            let changed: Bool
            switch section {
            case .math: changed = proposed.math != base.records.math
            case .english: changed = proposed.english != base.records.english
            case .academics: changed = proposed.academics != base.records.academics
            case .classroom: changed = proposed.classroom != base.records.classroom
            case .cards: changed = proposed.cards != base.records.cards
            case .media: changed = proposed.media != base.records.media
            }
            if !changed { continue }
            let path = section.path
            let current = History.allCases.filter { $0.owner == section }.allSatisfy { group in
                let count = counts[group.rawValue] ?? 0
                return counts[group.rawValue] == base.counts[group.rawValue]
                    && group.pages(count).allSatisfy { files[group.path($0)] == base.files[group.path($0)] }
            }
            guard current, base.files[path] == files[path] else {
                throw ContentError("学习记录", "另一窗口已修改这部分记录。请保留草稿并重新核对。")
            }
            switch section {
            case .math:
                try put(proposed.math, at: path)
                merged.math = proposed.math
            case .english:
                var value = proposed.english, old = records.english
                if value.words.count > History.words.inline {
                    value.words = Array(value.words.prefix(History.words.inline))
                }
                if counts[History.words.rawValue] != nil {
                    old.words = Array(old.words.prefix(History.words.inline))
                }
                value.attempts = []
                if counts[History.attempts.rawValue] != nil { old.attempts = [] }
                if files[path] == nil || old != value { try put(value, at: path) }
                try writeHistory(.words, \.english.words)
                try writeHistory(.attempts, \.english.attempts)
                merged.english = proposed.english
            case .academics:
                var value = proposed.academics, old = records.academics
                value.focus = []
                if counts[History.focus.rawValue] != nil { old.focus = [] }
                if files[path] == nil || old != value { try put(value, at: path) }
                try writeHistory(.focus, \.academics.focus)
                merged.academics = proposed.academics
            case .cards:
                let original = Dictionary(uniqueKeysWithValues: records.cards.map { ($0.id, $0) })
                for card in proposed.cards {
                    if let old = original[card.id], !card.reviews.starts(with: old.reviews) {
                        throw ContentError("复习卡片", "已有更新的反馈。请重新核对文字，原反馈没有改动。")
                    }
                }
                let first = proposed.cards.prefix(History.cards.inline)
                if files[path] == nil || !first.elementsEqual(records.cards.prefix(History.cards.inline))
                    || (counts[History.cards.rawValue] == nil && records.cards.count > History.cards.inline)
                {
                    try put(Array(first), at: path)
                }
                try writeHistory(.cards, \.cards)
                merged.cards = proposed.cards
            case .classroom:
                // The roster revision always changes with its children. Also
                // compare the child bytes, even for an externally edited index.
                let oldPaths = try classroomIndex?.paths() ?? []
                guard oldPaths.allSatisfy({ files[$0] == base.files[$0] }) else {
                    throw ContentError("课堂资料", "资料已在其他窗口更改，请保留草稿并重新核对。")
                }
                let index = try ClassroomIndex(proposed.classroom)
                let newPaths = try index.paths()
                for name in oldPaths.subtracting(newPaths) {
                    updated[name] = nil
                    hashes[name] = nil
                }
                func write<Value: Identifiable & Encodable & Equatable>(_ values: [Value], old: [Value]) throws
                where Value.ID == UUID {
                    let previous = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
                    for item in values {
                        try Task.checkCancellation()
                        let key = ClassroomIndex.path(item.id)
                        if files[key] != nil, previous[item.id] == item { continue }
                        try put(item, at: key)
                    }
                }
                try write(proposed.classroom.documents, old: records.classroom.documents)
                try write(proposed.classroom.results, old: records.classroom.results)
                try put(index, at: path)
                classroomFormat = 1
                merged.classroom = proposed.classroom
            case .media:
                try put(proposed.media, at: path)
                merged.media = proposed.media
            }
        }
        guard files != updated else { return self }
        let index = Index(
            version: 1, revision: UUID(), files: hashes, historyCounts: nextCounts.isEmpty ? nil : nextCounts,
            classroomFormat: classroomFormat)
        updated[Self.manifest] = try VaultWire.encode(index)
        var result = try Self.decode(updated, caching: self)
        guard result.records == merged else { throw Self.invalid }
        result.stamps = stamps.filter { updated[$0.key] == files[$0.key] }
        return result
    }
}

extension LearningArchive {
    /// Do not reassign an existing course, media, tombstone or review identity
    /// to an imported private object. Source references are not new identities.
    func checkOwnership(in catalog: Catalog? = nil, personal: Personal, assets: CloudAssets? = nil) throws {
        guard !identifiers.isEmpty else { return }
        func overlaps<T>(_ map: [UUID: T]) -> Bool {
            if map.count < identifiers.count { return map.keys.contains(where: identifiers.contains) }
            return identifiers.contains { map[$0] != nil }
        }
        guard !overlaps(catalog?.identities ?? [:]), !overlaps(personal.reviewEvents),
            !overlaps(personal.roles ?? [:]),
            !overlaps(personal.entries), !overlaps(personal.detachedAttachmentTimes ?? [:]),
            !overlaps(assets?.items ?? [:]),
            !personal.trash.contains(where: { identifiers.contains($0.id) }),
            !personal.boardCopies.contains(where: { identifiers.contains($0.id) })
        else { throw ContentError("学习记录", "学习项目编号已被课程、原件或个人记录占用。未合并任何记录。") }
    }
}

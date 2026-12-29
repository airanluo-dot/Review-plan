import Foundation
import StudyCore

/// The small roster controls display order. Each large private document or
/// accepted answer has its own UUID-addressed body and a manifest checksum.
/// Editing a note no longer journals every unrelated PDF's extracted text.
struct ClassroomIndex: Codable, Sendable {
    static let folder = "classroom-items"
    static let prefix = LearningArchive.directory + folder + "/"
    private let revision: UUID
    private let documents: [UUID]
    private let results: [UUID]

    init(_ record: ClassroomRecord) throws {
        revision = UUID()
        documents = record.documents.map(\.id)
        results = record.results.map(\.id)
        _ = try paths()
    }

    static func path(_ id: UUID) -> String { prefix + id.uuidString.lowercased() + ".json" }

    static func accepts(_ value: String) -> Bool {
        guard value.hasPrefix(prefix), value.hasSuffix(".json"), value.utf8.count == prefix.utf8.count + 41,
            let id = UUID(uuidString: String(value.dropFirst(prefix.count).dropLast(5)))
        else { return false }
        return value == path(id)
    }

    func paths() throws -> Set<String> {
        let count = documents.count + results.count
        guard count <= ContentPath.maxFiles else {
            throw ContentError("课堂资料", "资料和整理记录合计超过十万项。")
        }
        let ids = Set(documents).union(results)
        guard ids.count == count else { throw LearningArchive.invalid }
        return Set(ids.map(Self.path))
    }

    func read(from files: Files, previous: LearningArchive?) throws -> ClassroomRecord {
        func values<Value: Identifiable & Codable>(_ order: [UUID], old: [Value]) throws -> [Value]
        where Value.ID == UUID {
            let previousByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            return try order.map { id in
                try Task.checkCancellation()
                let path = Self.path(id)
                guard let data = files[path] else { throw LearningArchive.invalid }
                if let prior = previousByID[id], previous?.files[path] == data { return prior }
                let value = try LearningArchive.read(data, as: Value.self)
                guard value.id == id else { throw LearningArchive.invalid }
                return value
            }
        }
        var record = ClassroomRecord()
        record.documents = try values(documents, old: previous?.records.classroom.documents ?? [])
        record.results = try values(results, old: previous?.records.classroom.results ?? [])
        return record
    }

    static func enumerate(at base: URL, read: (String) throws -> Void) throws {
        let directory = base.appendingPathComponent(folder, isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileTree.directory(directory)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0 != ".DS_Store" }
        guard names.count <= ContentPath.maxFiles else { throw LearningArchive.invalid }
        for name in names {
            try Task.checkCancellation()
            let path = prefix + name
            guard accepts(path) else { throw LearningArchive.invalid }
            try read(path)
        }
    }
}

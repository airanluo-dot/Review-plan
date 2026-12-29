import Foundation
import StudyCore

/// Optional immutable review events use their own IDs, never counters from a
/// different device. Existing ReviewPlan progress stays the source for mastery.
public struct VaultReviewEvent: Equatable, Sendable, Identifiable {
    public enum Result: String, Sendable, CaseIterable, Codable { case again, hard, good, easy }
    public let id: UUID
    public let subjectID: UUID
    public let role: String
    public let date: Date
    public let result: Result

    public init(id: UUID = UUID(), subjectID: UUID, role: String, date: Date, result: Result) {
        self.id = id
        self.subjectID = subjectID
        self.role = role
        self.date = date
        self.result = result
    }

    public static let scheduleVersion = 1

    public static func schedules(_ input: [Self]) throws -> [UUID: Date] {
        var unique = [UUID: Self]()
        for event in input {
            guard unique[event.id] == nil || unique[event.id] == event, EventClock.valid(event.date) else {
                throw VaultWire.error("review-events")
            }
            unique[event.id] = event
        }
        var days = [UUID: Int](), due = [UUID: Date]()
        for event in unique.values.sorted(by: {
            $0.date == $1.date ? $0.id.vaultString < $1.id.vaultString : $0.date < $1.date
        }) {
            let last = days[event.subjectID] ?? 0
            let next: Int
            switch event.result {
            case .again: next = 1
            case .hard: next = max(1, last)
            case .good: next = min(365, max(2, last * 2))
            case .easy: next = min(365, max(4, last * 3))
            }
            days[event.subjectID] = next
            due[event.subjectID] = event.date.addingTimeInterval(TimeInterval(next * 86_400))
        }
        return due
    }
}

enum PortableValue: Equatable, Sendable {
    case entry(ProgressEntry)
    case board(VaultBoard, [VaultBoardVersion])
    case time(Date)
    case positions([UUID: ReadingPosition])
    case review(VaultReviewEvent)

    var category: String {
        switch self {
        case .entry: return "entries"
        case .board: return "boards"
        case .time: return "time-overrides"
        case .positions: return "positions"
        case .review: return "review-events"
        }
    }
}

struct PortableRecord: Equatable, Sendable {
    static let roles: Set<String> = ["folder-1", "folder-2", "folder-3", "module", "block", "attachment"]
    let id: UUID
    let role: String
    let value: PortableValue

    var subject: VaultSubject {
        if case .review = value { return .init(kind: "review-event", id: id) }
        return .state(value.category, id: id)
    }

    var owner: UUID {
        if case .review(let event) = value { return event.subjectID }
        return id
    }

    func path(in manifest: VaultManifest) -> String {
        manifest.stateRoot + "/" + value.category + "/" + id.vaultString + ".json"
    }

    init(id: UUID, role: String, value: PortableValue) {
        self.id = id
        self.role = role
        self.value = value
    }

    init(fields: VaultFields, category: String) throws {
        var json = fields
        try json.version()
        let key = try json.uuid("entityId")
        let role = try json.string("role")
        guard Self.roles.contains(role) else { throw VaultWire.error("role") }
        id = key
        self.role = role
        switch category {
        case "entries":
            var entry = ProgressEntry()
            guard case .flag(let favorite) = try json.take("favorite"),
                case .text(let note) = try json.take("note"),
                let mastery = try Mastery(rawValue: json.string("mastery"))
            else { throw VaultWire.error("entries") }
            entry.note = note
            entry.favorite = favorite
            entry.mastery = mastery
            value = .entry(entry)
        case "boards":
            guard role == "folder-3" else { throw VaultWire.error("role") }
            let board = try VaultBoard(fields: json.object("board"))
            var ids = Set<UUID>()
            let versions = try json.array("alternatives").map { value in
                guard case .object(let fields) = value else { throw VaultWire.error("alternatives") }
                let version = try VaultBoardVersion(fields: fields)
                guard ids.insert(version.id).inserted else { throw VaultWire.error("alternatives") }
                return version
            }
            value = .board(board, versions)
        case "time-overrides":
            guard role == "module" || role == "attachment" else { throw VaultWire.error("role") }
            value = .time(try json.takeDate("referenceTime"))
        case "positions":
            guard role == "folder-3" else { throw VaultWire.error("role") }
            let devices = try json.object("devices")
            guard !devices.isEmpty else { throw VaultWire.error("devices") }
            var positions = [UUID: ReadingPosition]()
            for (raw, record) in devices {
                guard let device = UUID(uuidString: raw), positions[device] == nil,
                    case .object(let fields) = record, fields["canvas"] != nil,
                    Set(fields.keys).isSubset(of: ["lesson", "module", "block", "anchor", "canvas", "fraction"])
                else { throw VaultWire.error("devices") }
                let position = try JSONDecoder().decode(ReadingPosition.self, from: VaultWire.encode(fields))
                guard position.lesson == key, position.fraction.map({ (0...1).contains($0) }) ?? true else {
                    throw VaultWire.error("positions")
                }
                positions[device] = position
            }
            value = .positions(positions)
        case "review-events":
            let owner = try json.uuid("subjectId")
            guard owner != id, let result = try VaultReviewEvent.Result(rawValue: json.string("result")),
                try json.nonnegative("scheduleVersion") == Int64(VaultReviewEvent.scheduleVersion)
            else { throw VaultWire.error("review-events") }
            value = .review(
                .init(
                    id: key, subjectID: owner, role: role, date: try json.takeDate("referenceTime"), result: result)
            )
        default: throw VaultWire.error("state")
        }
        guard json.isEmpty else { throw VaultWire.error("state") }
    }

    func checkedFields() throws -> VaultFields {
        var fields: VaultFields = ["schemaVersion": .number(1), "entityId": .uuid(id), "role": .text(role)]
        switch value {
        case .entry(let entry):
            fields["mastery"] = .text(entry.mastery.rawValue)
            fields["favorite"] = .flag(entry.favorite)
            fields["note"] = .text(entry.note)
        case .time(let date):
            fields["referenceTime"] = .date(date)
        case .board(let board, let alternatives):
            fields["board"] = .object(board.fields)
            fields["alternatives"] = .array(alternatives.map { .object($0.fields) })
        case .positions(let devices):
            var values = VaultFields()
            for (device, position) in devices {
                values[device.vaultString] = .object(try VaultWire.fields(VaultWire.encode(position)))
            }
            fields["devices"] = .object(values)
        case .review(let event):
            fields["subjectId"] = .uuid(event.subjectID)
            fields["scheduleVersion"] = .number(Decimal(VaultReviewEvent.scheduleVersion))
            fields["referenceTime"] = .date(event.date)
            fields["result"] = .text(event.result.rawValue)
        }
        guard try Self(fields: fields, category: value.category) == self else { throw VaultWire.error("state") }
        return fields
    }

    func encoded() throws -> Data { try VaultWire.encode(checkedFields()) }
}

extension VaultFormat {
    func personalRecord(_ blob: VaultBlob, category: String) throws -> PortableRecord {
        let limit = category == "boards" ? budget.maxBoardBytes : budget.maxTextBytes
        return try PortableRecord(
            fields: VaultWire.fields(objects.readChecked(blob, limit: limit)), category: category)
    }

    func relatedRecords(
        in snapshot: VaultSnapshot, manifest: VaultManifest, _ action: (String, PortableRecord) throws -> Void
    )
        throws
    {
        let prefix = manifest.stateRoot + "/"
        for (path, ref) in snapshot.files where path.hasPrefix(prefix) {
            let parts = path.dropFirst(prefix.count).split(separator: "/")
            guard parts.count == 2 else { throw VaultWire.error("state") }
            let record = try personalRecord(ref, category: String(parts[0]))
            guard record.path(in: manifest) == path else { throw VaultWire.error("entityId") }
            try action(path, record)
        }
    }

    func inspectPersonal(_ snapshot: VaultSnapshot, index: inout VaultIndex, enforcingLifecycle: Bool) throws {
        let manifest = index.manifest
        var pastRoles = [UUID: String]()
        for item in index.tombstones.values where item.subject.scope == nil {
            let role =
                ["course": "folder-1", "unit": "folder-2", "lesson": "folder-3"][item.entityKind] ?? item.entityKind
            pastRoles[item.entityId] = role
        }
        var noteOwners = [UUID: UUID](), copies = Set<UUID>()
        try relatedRecords(in: snapshot, manifest: manifest) { path, record in
            guard manifest.personalStatePolicy == "private-repository-only" else {
                throw ContentError(path, "这个资料库不允许私人记录。")
            }
            let owner = record.owner
            let expected = index.entities[owner]?.role ?? pastRoles[owner]
            guard !enforcingLifecycle || expected == record.role else {
                throw ContentError(path, "私人记录和对应课程身份不匹配，已停止合并。")
            }
            if case .review = record.value {
                guard index.entities[record.id] == nil, index.operationPaths[record.id] == nil,
                    manifest.vaultId != record.id
                else { throw VaultWire.error("review-events") }
                index.eventBlobs[record.id] = snapshot.files[path]
            }
            if case .board(let current, let alternatives) = record.value {
                for copy in alternatives {
                    guard copies.insert(copy.id).inserted, index.entities[copy.id] == nil,
                        index.operationPaths[copy.id] == nil
                    else { throw VaultWire.error("alternatives") }
                }
                for board in [current] + alternatives.map(\.board) {
                    for id in board.notes {
                        guard index.entities[id] == nil, noteOwners[id].map({ $0 == owner }) ?? true
                        else { throw VaultWire.error("nodes") }
                        noteOwners[id] = owner
                    }
                    for id in board.sources {
                        if let entity = index.entities[id], entity.kind != "block" {
                            throw ContentError(path, "白板引用的编号已改为不同类型。")
                        }
                    }
                    index.referenceCount += board.sources.count
                }
            }
            if case .positions(let positions) = record.value {
                for reference in positions.values {
                    for (id, kind) in [
                        (reference.module, "module"), (reference.anchor, "block"), (reference.block, "block"),
                    ] {
                        if let id, let entity = index.entities[id], entity.kind != kind {
                            throw VaultWire.error("positions")
                        }
                    }
                    index.referenceCount += 1
                }
            }
            index.statePaths[path] = record.id
            index.stateSubjects[path] = record.subject
            index.stateOwners[path] = owner
            index.subjectPaths[record.subject] = path
        }
        guard copies.isDisjoint(with: noteOwners.keys) else { throw VaultWire.error("alternatives") }
        index.boardIdentities = copies.union(noteOwners.keys)
    }

    public func reviewEvents(in snapshot: VaultSnapshot) throws -> [VaultReviewEvent] {
        var events = [VaultReviewEvent]()
        try relatedRecords(in: snapshot, manifest: snapshot.manifest(using: objects)) { _, record in
            if case .review(let event) = record.value { events.append(event) }
        }
        return events.sorted { $0.id.vaultString < $1.id.vaultString }
    }

    public func recording(
        _ event: VaultReviewEvent, in snapshot: VaultSnapshot, scope: PersonalScope
    ) throws -> VaultSnapshot {
        let manifest = try snapshot.manifest(using: objects)
        guard scope.progress, manifest.personalStatePolicy == "private-repository-only" else {
            throw CloudTransportError.forbidden
        }
        let record = PortableRecord(id: event.id, role: event.role, value: .review(event))
        let path = record.path(in: manifest)
        var next = snapshot
        if let old = snapshot.files[path] {
            guard try personalRecord(old, category: "review-events") == record else {
                throw VaultWire.error("review-events")
            }
            return snapshot
        }
        next.files[path] = try objects.store(record.encoded())
        _ = try validate(next)
        return next
    }
}

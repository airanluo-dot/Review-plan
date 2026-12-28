import Foundation
import StudyCore

/// The StudyCanvas v1 authoring subset. StudyStore intentionally does not link
/// the drawing/UI module. Unknown layout keys fail closed before any upload.
struct VaultBoard: Equatable, Sendable {
    let fields: VaultFields
    let notes: Set<UUID>
    let sources: Set<UUID>

    init(local data: Data) throws {
        var fields = try VaultWire.fields(data)
        let viewport = try fields.object("viewport")
        guard Set(viewport.keys) == ["translation", "scale"],
            case .number(let scale) = viewport["scale"], scale >= Decimal(1) / Decimal(10_000_000), scale <= 8,
            case .array(let translation) = viewport["translation"], translation.count == 2,
            translation.allSatisfy({ item in
                if case .number(let n) = item { return n >= -800_100_000 && n <= 800_100_000 }
                return false
            })
        else { throw VaultWire.error("viewport") }
        let selected = fields["selectedNoteID"] != nil ? try fields.uuid("selectedNoteID") : nil
        try self.init(fields: fields)
        if let selected, !notes.contains(selected) { throw VaultWire.error("selectedNoteID") }
    }

    init(fields: VaultFields) throws {
        var payload = fields
        try payload.version("version")
        let nodes = try payload.array("nodes")
        let hidden = try payload.array("hiddenIDs")
        guard payload.isEmpty else { throw VaultWire.error("board") }
        var seen = Set<UUID>(), notes = Set<UUID>()
        for node in nodes {
            guard case .object(var values) = node else { throw VaultWire.error("nodes") }
            let id = try values.uuid("id")
            guard seen.insert(id).inserted else { throw VaultWire.error("id") }
            if let text = values.removeValue(forKey: "privateText") {
                guard case .text = text else { throw VaultWire.error("privateText") }
                notes.insert(id)
            }
            let frame = try values.array("frame")
            guard values.isEmpty, frame.count == 2, case .array(let origin) = frame[0],
                case .array(let size) = frame[1], origin.count == 2, size.count == 2,
                case .number(let x) = origin[0], case .number(let y) = origin[1],
                case .number(let width) = size[0], case .number(let height) = size[1],
                x >= -100_000_000, x <= 100_000_000, y >= -100_000_000, y <= 100_000_000,
                width >= 240, width <= 2048, height >= 144, height <= 2048
            else { throw VaultWire.error("frame") }
        }
        for scalar in hidden {
            guard let text = scalar.text, let id = UUID(uuidString: text), seen.insert(id).inserted else {
                throw VaultWire.error("hiddenIDs")
            }
        }
        self.fields = fields
        self.notes = notes
        self.sources = seen.subtracting(notes)
    }

    func installed(preserving local: Data?) throws -> Data {
        var result = fields
        let original = try local.map { try VaultWire.fields($0) }
        if let local, try VaultBoard(local: local) == self { return local }
        result["viewport"] =
            original?["viewport"]
            ?? .object([
                "scale": .number(1), "translation": .array([.number(24), .number(24)]),
            ])
        if let selected = original?["selectedNoteID"]?.text, let id = UUID(uuidString: selected), notes.contains(id)
        {
            result["selectedNoteID"] = .text(selected)
        }
        let data = try VaultWire.encode(result)
        _ = try VaultBoard(local: data)
        return data
    }

    func remapping(_ ids: [UUID: UUID]) throws -> VaultBoard {
        var result = fields
        var values = fields
        result["nodes"] = .array(
            try values.array("nodes").map {
                guard case .object(var node) = $0, let text = node["id"]?.text, let id = UUID(uuidString: text)
                else {
                    throw VaultWire.error("nodes")
                }
                if let replacement = ids[id] { node["id"] = .uuid(replacement) }
                return VaultValue.object(node)
            })
        result["hiddenIDs"] = .array(
            try values.array("hiddenIDs").map {
                guard let text = $0.text, let id = UUID(uuidString: text) else {
                    throw VaultWire.error("hiddenIDs")
                }
                return ids[id].map(VaultValue.uuid) ?? $0
            })
        return try VaultBoard(fields: result)
    }
}

struct VaultBoardVersion: Equatable, Sendable {
    let id: UUID
    let saved: Date
    let board: VaultBoard

    init(id: UUID, saved: Date, board: VaultBoard) {
        self.id = id
        self.saved = saved
        self.board = board
    }

    init(fields: VaultFields) throws {
        var json = fields
        id = try json.uuid("id")
        saved = try json.takeDate("saved")
        board = try VaultBoard(fields: json.object("board"))
        guard json.isEmpty else { throw VaultWire.error("alternatives") }
    }

    var fields: VaultFields {
        ["id": .uuid(id), "saved": .date(saved), "board": .object(board.fields)]
    }
}

extension VaultValue {
    // A decimal string preserves the full representable Date value, including
    // pre-1970 instants, without losing precision to a milliseconds formatter.
    static func date(_ date: Date) -> Self { .text(String(date.timeIntervalSinceReferenceDate)) }
}

extension Dictionary where Key == String, Value == VaultValue {
    mutating func takeDate(_ key: String) throws -> Date {
        let encoded = try string(key, limit: 32)
        guard let value = Double(encoded), value.isFinite else { throw VaultWire.error(key) }
        let date = Date(timeIntervalSinceReferenceDate: value)
        guard EventClock.valid(date) else { throw VaultWire.error(key) }
        return date
    }
}

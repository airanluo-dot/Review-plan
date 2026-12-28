import Foundation
import StudyCore

extension VaultIndex {
    var timeKeys: [UUID: String] {
        var result = [UUID: String]()
        for (id, entity) in entities {
            switch entity.kind {
            case "module": result[id] = "module:\(id)"
            case "attachment":
                if let lesson = entity.parentId, let asset = attachments[id] {
                    result[id] = "asset:\(lesson)/\(asset.relativePath)"
                }
            default: continue
            }
        }
        return result
    }
}

extension VaultFormat {
    /// Explicit field projection only. Local records such as imports, trash,
    /// authorization, backup paths, and the current viewport have no encoder.
    /// Disabled categories are preserved as opaque *remote* Git references.
    public func projectPersonal(
        _ personal: Personal, into snapshot: VaultSnapshot, scope: PersonalScope, deviceID: UUID,
        previous: VaultSnapshot? = nil, timeKeysAreCurrent: Bool = false
    ) throws -> VaultSnapshot {
        let manifest = try snapshot.manifest(using: objects)
        let prefix = manifest.stateRoot + "/"
        var next = snapshot
        if let previous {
            guard try previous.manifest(using: objects).vaultId == manifest.vaultId else {
                throw CloudTransportError.identityChanged
            }
            for (path, ref) in previous.files where path.hasPrefix(prefix) && next.files[path] == nil {
                next.files[path] = ref
            }
        }
        guard scope != .none, manifest.personalStatePolicy == "private-repository-only" else { return next }
        let contents = try inventory(snapshot)
        let past = try previous.map { try inventory($0) }
        let currentKeys = contents.timeKeys
        let oldKeys = past?.timeKeys ?? [:]
        var known = [UUID: String]()
        for (id, item) in contents.entities { known[id] = item.role }
        for (id, item) in past?.entities ?? [:] where known[id] == nil { known[id] = item.role }
        var positions = [UUID: [UUID: ReadingPosition]]()
        var saved = [String: VaultBlob]()
        try relatedRecords(in: next, manifest: manifest) { path, record in
            known[record.owner] = known[record.owner] ?? record.role
            switch record.value {
            case .entry where scope.progress, .board where scope.boards:
                break
            case .time where scope.times:
                // A deleted attachment can still carry a private time. Leave it
                // attached to its old UUID while no local key can represent it.
                if currentKeys[record.id] == nil && oldKeys[record.id] == nil
                    && personal.detachedAttachmentTimes?[record.id] == nil
                {
                    return
                }
            case .positions(let devices) where scope.reading:
                var others = devices
                others[deviceID] = nil
                positions[record.id] = others
            default: return
            }
            saved[path] = next.files[path]
            next.files[path] = nil
        }

        func put(_ id: UUID, value: PortableValue) throws {
            // Unknown old IDs remain in Personal and are never guessed by title.
            guard let role = known[id] else { return }
            if let observed = personal.roles?[id], observed != role { throw VaultWire.error("role") }
            let record = PortableRecord(id: id, role: role, value: value)
            let path = record.path(in: manifest)
            if let old = saved[path], try personalRecord(old, category: value.category) == record {
                next.files[path] = old
            } else {
                next.files[path] = try objects.store(record.encoded())
            }
        }

        if scope.progress {
            for (id, value) in personal.entries { try put(id, value: .entry(value)) }
            for event in personal.reviewEvents.values {
                try Task.checkCancellation()
                guard let role = known[event.subjectID] else { continue }
                guard role == event.role else { throw VaultWire.error("review-events") }
                let record = PortableRecord(id: event.id, role: role, value: .review(event))
                let path = record.path(in: manifest)
                if let existing = next.files[path] {
                    guard try personalRecord(existing, category: "review-events") == record else {
                        throw VaultWire.error("review-events")
                    }
                } else {
                    next.files[path] = try objects.store(record.encoded())
                }
            }
        }
        if scope.boards {
            let copies = Dictionary(grouping: personal.boardCopies, by: \.lesson)
            for (id, data) in personal.boards where known[id] != nil {
                let board = try VaultBoard(local: data)
                let alternatives = try (copies[id] ?? []).map {
                    VaultBoardVersion(id: $0.id, saved: $0.saved, board: try VaultBoard(local: $0.data))
                }.sorted { $0.id.vaultString < $1.id.vaultString }
                try put(id, value: .board(board, alternatives))
            }
            guard copies.keys.allSatisfy({ personal.boards[$0] != nil || known[$0] == nil }) else {
                throw ContentError("白板", "存在没有主白板的旧版本。请先在本机核对记录。")
            }
        }
        if scope.times {
            let overrides = try personal.portableTimeKeys() ?? [:]
            let detached = personal.detachedAttachmentTimes ?? [:]
            let all = Set(currentKeys.keys).union(oldKeys.keys).union(detached.keys)
            let owners = Dictionary(uniqueKeysWithValues: oldKeys.map { ($0.value, $0.key) })
            for id in all {
                let date: Date?
                if let retained = detached[id] {
                    guard known[id] == nil || known[id] == "attachment" else { throw VaultWire.error("role") }
                    date = retained
                } else if timeKeysAreCurrent {
                    // The Library already moved or detached the path-keyed
                    // override in the same journal edit as the original.
                    date =
                        currentKeys[id].flatMap { overrides[$0] }
                        ?? (known[id] == "module" ? overrides["module:\(id)"] : nil)
                } else {
                    // During a legacy migration the old keys still designate
                    // their original UUIDs, including a swap of two filenames.
                    let fresh = currentKeys[id].flatMap {
                        owners[$0] == nil || owners[$0] == id ? overrides[$0] : nil
                    }
                    date = fresh ?? oldKeys[id].flatMap { overrides[$0] }
                }
                if let date { try put(id, value: .time(date)) }
            }
        }
        if scope.reading {
            for (lesson, position) in personal.positions where known[lesson] != nil {
                positions[lesson, default: [:]][deviceID] = position
            }
            for (id, devices) in positions where !devices.isEmpty { try put(id, value: .positions(devices)) }
        }
        return next
    }

    /// Keep device-only records in place. A missing private file alone cannot
    /// erase an entry, and no remote position is pushed into an open window.
    public func applyPersonal(
        from snapshot: VaultSnapshot, to personal: Personal, scope: PersonalScope, deviceID: UUID,
        previous: VaultSnapshot? = nil, migratingAttachments: Bool = false
    ) throws -> Personal {
        let manifest = try snapshot.manifest(using: objects)
        let shared = scope != .none && manifest.personalStatePolicy == "private-repository-only"
        guard
            shared || personal.detachedAttachmentTimes != nil
                || (previous != nil
                    && (personal.eventTimes != nil || (migratingAttachments && !personal.trash.isEmpty)))
        else { return personal }
        let current = try shared || migratingAttachments ? validate(snapshot) : inventory(snapshot)
        let old = try previous.map { try migratingAttachments ? validate($0) : inventory($0) }
        if let old { try old.requireCompatible(current) }
        let oldKeys = old?.timeKeys ?? [:], currentKeys = current.timeKeys
        var result = personal
        let aliases = migratingAttachments ? old?.adoptedOriginalIDs(in: current) ?? [:] : [:]
        if !aliases.isEmpty {
            for index in result.trash.indices {
                guard let prior = result.trash[index].archive?.dependencies else { continue }
                result.trash[index].archive?.dependencies = prior.map {
                    ArchivedDependency(id: aliases[$0.id] ?? $0.id, relativePath: $0.relativePath)
                }
                try result.trash[index].validateArchive()
            }
        }
        var times = try result.portableTimeKeys() ?? [:]
        // Remove every old key before applying new keys. An attachment can
        // disappear and another can reuse its filename within the same pull.
        var moved = [String: Date]()
        for (id, key) in oldKeys where old?.attachments[id] != nil {
            let canonical = aliases[id] ?? id
            let next = currentKeys[canonical]
            guard key != next, let value = times.removeValue(forKey: key) else { continue }
            if let next { moved[next] = value } else { try result.retainDetachedTime(value, for: canonical) }
        }
        for (id, value) in result.detachedAttachmentTimes ?? [:] {
            guard current.attachments[id] != nil, let next = currentKeys[id] else { continue }
            guard moved[next] == nil || moved[next] == value else { throw VaultWire.error("eventTimes") }
            moved[next] = value
            result.detachedAttachmentTimes?[id] = nil
        }
        if result.detachedAttachmentTimes?.isEmpty == true { result.detachedAttachmentTimes = nil }
        for (target, date) in moved {
            guard times[target] == nil || times[target] == date else {
                throw ContentError("个人时间", "附件移到了另一个已有私人时间的位置，请先核对两份记录。")
            }
            times[target] = date
        }
        result.eventTimes = times.isEmpty ? nil : times
        guard shared else { return result }
        var boardsToReplace = Set<UUID>(), replacements = [BoardCopy]()
        var existing = [UUID: BoardCopy]()
        for copy in personal.boardCopies {
            guard existing[copy.id] == nil else { throw VaultWire.error("alternatives") }
            existing[copy.id] = copy
        }
        for subject in current.openDeletes.keys {
            switch subject.scope {
            case "entries" where scope.progress: result.entries[subject.id] = nil
            case "boards" where scope.boards:
                result.boards[subject.id] = nil
                boardsToReplace.insert(subject.id)
            case "time-overrides" where scope.times:
                times[currentKeys[subject.id] ?? "module:\(subject.id)"] = nil
                result.detachedAttachmentTimes?[subject.id] = nil
            default: break
            }
        }
        try relatedRecords(in: snapshot, manifest: manifest) { _, record in
            switch record.value {
            case .review(let event) where scope.progress:
                try result.mergeReviewEvents([event])
            case .entry(let entry) where scope.progress:
                try result.observe(record.id, as: record.role)
                result.entries[record.id] = entry
            case .time(let date) where scope.times:
                if record.role == "module" {
                    try result.observe(record.id, as: "module")
                    times["module:\(record.id)"] = date
                } else if let key = currentKeys[record.id], let lesson = current.entities[record.id]?.parentId {
                    try result.observe(lesson, as: "folder-3")
                    times[key] = date
                } else {
                    // The merged record is authoritative for this absent UUID.
                    // Its old path may now be occupied by an unrelated original.
                    result.detachedAttachmentTimes?[record.id] = nil
                    try result.retainDetachedTime(date, for: record.id)
                }
            case .board(let board, let versions) where scope.boards:
                try result.observe(record.id, as: "folder-3")
                boardsToReplace.insert(record.id)
                result.boards[record.id] = try board.installed(preserving: personal.boards[record.id])
                for version in versions {
                    let before = existing[version.id]
                    guard before == nil || before?.lesson == record.id else {
                        throw VaultWire.error("alternatives")
                    }
                    let bytes = try version.board.installed(preserving: before?.data)
                    replacements.append(.init(id: version.id, lesson: record.id, saved: version.saved, data: bytes))
                }
            default: break
            }
        }
        if scope.times { result.eventTimes = times.isEmpty ? nil : times }
        if result.detachedAttachmentTimes?.isEmpty == true { result.detachedAttachmentTimes = nil }
        if !boardsToReplace.isEmpty {
            let others = personal.boardCopies.filter { !boardsToReplace.contains($0.lesson) }
            let next = others + replacements
            if next.count != personal.boardCopies.count || !next.allSatisfy({ existing[$0.id] == $0 }) {
                result.alternatives = next.sorted {
                    $0.saved == $1.saved ? $0.id.vaultString < $1.id.vaultString : $0.saved > $1.saved
                }
            }
        }
        _ = try result.encoded()
        return result
    }

    public func readingPositions(in snapshot: VaultSnapshot) throws -> [UUID: [UUID: ReadingPosition]] {
        var devices = [UUID: [UUID: ReadingPosition]]()
        try relatedRecords(in: snapshot, manifest: snapshot.manifest(using: objects)) { _, item in
            if case .positions(let positions) = item.value {
                for (device, position) in positions { devices[device, default: [:]][item.id] = position }
            }
        }
        return devices
    }
}

extension Personal {
    /// Legacy keys were strings, and old writers could choose either UUID
    /// spelling. Normalize only the identity field, never an attachment name.
    func portableTimeKeys() throws -> [String: Date]? {
        guard let eventTimes else { return nil }
        var result = [String: Date]()
        for (key, date) in eventTimes {
            let canonical: String
            if key.hasPrefix("module:"), let id = UUID(uuidString: String(key.dropFirst(7))) {
                canonical = "module:" + id.uuidString
            } else if key.hasPrefix("asset:"), let slash = key.firstIndex(of: "/"),
                let id = UUID(uuidString: String(key[..<slash].dropFirst(6)))
            {
                let path = String(key[key.index(after: slash)...])
                try ContentPath.validate(path)
                guard path.hasPrefix("附件/") else { throw VaultWire.error("eventTimes") }
                canonical = "asset:" + id.uuidString + "/" + path
            } else {
                throw VaultWire.error("eventTimes")
            }
            guard EventClock.valid(date), result[canonical] == nil || result[canonical] == date else {
                throw ContentError("个人时间", "同一编号有两份不同的旧时间记录，请先核对原始资料。")
            }
            result[canonical] = date
        }
        return result
    }
}

private extension VaultIndex {
    /// Only an initial migration can adopt a different UUID. Mirror the
    /// verified legacy lesson, path, size, bytes and operation exclusions of
    /// VaultMigration, so an ordinary same-name upload never inherits data.
    func adoptedOriginalIDs(in accepted: VaultIndex) -> [UUID: UUID] {
        let guarded = Set([self, accepted].flatMap { $0.tombstones.values.map(\.entityId) })
            .union([self, accepted].flatMap { $0.receipts.values.flatMap { $0.entityMap.map(\.entityId) } })
        let destinations = Dictionary(uniqueKeysWithValues: accepted.timeKeys.map { ($0.value, $0.key) })
        var aliases = [UUID: UUID]()
        for (id, key) in timeKeys {
            guard let provisional = attachments[id], accepted.entities[id] == nil,
                let owner = destinations[key], entities[owner] == nil,
                !guarded.contains(id), !guarded.contains(owner), let item = accepted.attachments[owner],
                provisional.relativePath.utf8.elementsEqual(item.relativePath.utf8),
                provisional.byteLength == item.byteLength, provisional.contentHash.hex == item.contentHash.hex
            else { continue }
            aliases[id] = owner
        }
        return aliases
    }
}

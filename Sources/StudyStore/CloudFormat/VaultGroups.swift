import Foundation
import StudyCore

struct VaultSide {
    let snapshot: VaultSnapshot
    let index: VaultIndex

    func files(_ paths: Set<String>) -> [String: VaultBlob] {
        var result = [String: VaultBlob](minimumCapacity: paths.count)
        for path in paths {
            if let key = snapshot.files.index(forKey: path) {
                result[snapshot.files[key].key] = snapshot.files[key].value
            }
        }
        return result
    }

    func node(_ id: UUID) -> VaultNode? {
        guard let entity = index.entities[id], entity.kind != "block" else { return nil }
        let name: String
        switch entity.kind {
        case "course", "unit", "lesson": name = (entity.directory as NSString).lastPathComponent
        case "attachment": name = index.attachments[id]?.relativePath ?? ""
        default: name = (entity.path as NSString).lastPathComponent
        }
        return VaultNode(
            id: id, kind: entity.kind, slot: .init(parent: entity.parentId, name: name),
            blob: entity.blob, asset: index.attachments[id])
    }
}

struct VaultNode: Equatable {
    struct Slot: Equatable {
        let parent: UUID?
        let name: String

        static func == (lhs: Slot, rhs: Slot) -> Bool {
            lhs.parent == rhs.parent && lhs.name.utf8.elementsEqual(rhs.name.utf8)
        }
    }
    let id: UUID
    let kind: String
    let slot: Slot
    let blob: VaultBlob
    let asset: VaultAttachment?

    var level: Int {
        switch kind {
        case "course": return 0
        case "unit": return 1
        case "lesson": return 2
        default: return 3
        }
    }
}

struct VaultGroup {
    let id: UUID
    var ids = Set<UUID>()
    var paths = Set<String>()
    // Receipts are immutable and never edited as part of a normal content
    // merge. A new remote receipt referencing an unresolved group belongs only
    // in the confirmed remote tree until its referenced entities are visible.
    var dependentReceipts = Set<String>()
    var state = Set<String>()
    var operations = Set<UUID>()
    var lessons = Set<UUID>()
    var fileTimes = Set<UUID>()

    /// Bind a user's choice to the exact versions compared, not to the group
    /// ID alone. A later edit invalidates the choice and requires a new preview.
    func conflict(_ issue: VaultOverlap, base: VaultSide?, local: VaultSide, remote: VaultSide) -> VaultConflict {
        let ordered = paths.union(dependentReceipts).sorted()
        let sources = [base, local, remote]
        var fingerprint = Data(id.vaultString.utf8)
        for path in ordered {
            fingerprint.append(0)
            fingerprint.append(contentsOf: path.utf8)
            for input in sources {
                fingerprint.append(0)
                if let ref = input?.snapshot.files[path] { fingerprint.append(contentsOf: ref.oid.utf8) }
            }
        }
        func location(_ side: VaultSide?) -> String? {
            guard let side else { return nil }
            if let path = issue.path, side.snapshot.files[path] != nil { return path }
            if let id = issue.entity { return side.index.entities[id]?.path }
            if issue.path != nil { return nil }
            let content = side.index.manifest.contentRoot + "/"
            return ordered.first(where: { $0.hasPrefix(content) && side.snapshot.files[$0] != nil })
                ?? ordered.first(where: { side.snapshot.files[$0] != nil })
        }
        let b = location(base), l = location(local), r = location(remote)
        let focus = versions(id: Digest.of(fingerprint), base: base, local: local, remote: remote, b: b, l: l, r: r)
        let other = related(to: focus, base: base, local: local, remote: remote)
        return .init(
            id: focus.id, groupID: id.vaultString, paths: ordered, reason: issue.reason,
            basePath: b, localPath: l, remotePath: r, base: focus.base, local: focus.local, remote: focus.remote,
            originals: focus.originals, relatedFiles: other.isEmpty ? nil : other,
            needsHistoricalVersion: issue.needsHistory ? true : nil)
    }
}

/// Only a lesson and its dependencies share a decision by default. A structural
/// change to an ancestor, cross-lesson move, or path collision joins groups.
/// This keeps independent lessons publishable without breaking references.
private struct VaultComponents {
    var parents = [UUID: UUID]()

    mutating func root(_ id: UUID) -> UUID {
        var current = id
        while let parent = parents[current] { current = parent }
        if id != current { parents[id] = current }
        return current
    }

    mutating func join(_ a: UUID, _ b: UUID) {
        let x = root(a), y = root(b)
        guard x != y else { return }
        if x.vaultString < y.vaultString { parents[y] = x } else { parents[x] = y }
    }
}

struct VaultInputs {
    let base: VaultSide?
    let local: VaultSide
    let remote: VaultSide
    let remoteCommit: String

    var sides: [VaultSide] { [base, local, remote].compactMap { $0 } }
    var manifest: VaultManifest { remote.index.manifest }

    func groups() throws -> [VaultGroup] {
        var components = VaultComponents()
        var names = [String: UUID]()
        var structural = Set<UUID>()
        var pending = Set<UUID>()
        for side in sides {
            for entity in side.index.entities.values where ["course", "unit"].contains(entity.kind) {
                let id = entity.id
                if !pending.insert(id).inserted { continue }
                let b = base?.node(id), l = local.node(id), r = remote.node(id)
                if l?.slot != r?.slot || (b != nil && (l?.slot != b?.slot || r?.slot != b?.slot))
                    || (l != b && r != b && l != r)
                {
                    structural.insert(id)
                }
            }
        }
        for side in sides {
            for entity in side.index.entities.values {
                try Task.checkCancellation()
                if let parent = entity.parentId,
                    structural.contains(parent) || ["module", "attachment", "block"].contains(entity.kind)
                {
                    components.join(entity.id, parent)
                }
                if entity.kind == "block" { continue }
                let key = ContentPath.key(entity.path)
                if let other = names[key] { components.join(other, entity.id) }
                names[key] = entity.id
            }
            for record in side.index.tombstones.values {
                if let parent = record.parentId,
                    structural.contains(parent) || ["module", "attachment", "block"].contains(record.entityKind)
                {
                    components.join(record.entityId, parent)
                }
            }
            for (path, id) in side.index.statePaths {
                if let owner = side.index.stateOwners[path] { components.join(owner, id) }
            }
        }
        var output = [UUID: VaultGroup]()
        for side in sides {
            for entity in side.index.entities.values {
                let root = components.root(entity.id)
                output[root, default: .init(id: root)].ids.insert(entity.id)
                output[root]?.paths.insert(entity.path)
                if entity.kind == "lesson" { output[root]?.lessons.insert(entity.id) }
            }
            for (lesson, path) in side.index.registryPaths {
                let root = components.root(lesson)
                output[root, default: .init(id: root)].paths.insert(path)
            }
            for (id, path) in side.index.fileTimePaths {
                let root = components.root(id)
                output[root, default: .init(id: root)].paths.insert(path)
                output[root]?.fileTimes.insert(id)
            }
            for (path, owner) in side.index.stateOwners {
                let root = components.root(owner)
                output[root, default: .init(id: root)].paths.insert(path)
                output[root]?.state.insert(path)
            }
            for receipt in side.index.receipts.values {
                for mapping in receipt.entityMap {
                    let root = components.root(mapping.entityId)
                    output[root, default: .init(id: root)].dependentReceipts.insert(
                        receipt.path(in: side.index.manifest))
                }
            }
            for (op, path) in side.index.operationPaths {
                guard let id = side.index.tombstones[op]?.entityId ?? side.index.restores[op]?.entityId else {
                    throw CloudTransportError.invalidObject
                }
                let root = components.root(id)
                output[root, default: .init(id: root)].paths.insert(path)
                output[root]?.operations.insert(op)
            }
        }
        return output.values.sorted { $0.id.vaultString < $1.id.vaultString }
    }
}

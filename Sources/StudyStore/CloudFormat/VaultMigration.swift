import Foundation
import StudyCore

private struct AcceptedAsset {
    let provisional: VaultAttachment
    let confirmed: VaultAttachment
    let blob: VaultBlob
}

extension VaultFormat {
    /// A SHA alone does not assign identity. Both clients must be migrating
    /// the same legacy lesson/key and bytes, and neither ID can already be in
    /// the common baseline or in a durable operation/receipt.
    func adoptingMigratedAttachments(_ inputs: VaultInputs, forwarding: Bool) throws -> VaultInputs {
        let witness = forwarding ? inputs.base ?? inputs.local : inputs.local
        let remote = inputs.remote
        let occupied = Set(witness.index.entities.keys)
        let evidence = [witness, remote] + (forwarding ? [] : [inputs.base].compactMap { $0 })
        let guarded = Set(evidence.flatMap { $0.index.tombstones.values.map(\.entityId) })
            .union(evidence.flatMap { $0.index.receipts.values.flatMap { $0.entityMap.map(\.entityId) } })
        var aliases = [UUID: AcceptedAsset]()
        for (lesson, source) in witness.index.registries {
            guard let accepted = remote.index.registries[lesson] else { continue }
            let byName = Dictionary(uniqueKeysWithValues: accepted.attachments.map { ($0.relativePath, $0) })
            for item in source.attachments {
                guard let winner = byName[item.relativePath], winner.id != item.id, !occupied.contains(winner.id),
                    !guarded.contains(winner.id), !guarded.contains(item.id),
                    item.relativePath.utf8.elementsEqual(winner.relativePath.utf8),
                    item.contentHash.hex == winner.contentHash.hex, item.byteLength == winner.byteLength,
                    remote.index.entities[item.id] == nil, let blob = remote.index.entities[winner.id]?.blob,
                    forwarding
                        || (inputs.base?.index.entities[item.id] == nil
                            && inputs.base?.index.entities[winner.id] == nil)
                else { continue }
                aliases[item.id] = .init(provisional: item, confirmed: winner, blob: blob)
            }
        }
        guard !aliases.isEmpty else { return inputs }
        let base = try forwarding ? reidentifying(witness, with: aliases) : inputs.base
        let local = try reidentifying(inputs.local, with: aliases)
        return VaultInputs(base: base, local: local, remote: remote, remoteCommit: inputs.remoteCommit)
    }

    private func reidentifying(_ side: VaultSide, with aliases: [UUID: AcceptedAsset]) throws -> VaultSide {
        let manifest = side.index.manifest
        var next = side.snapshot
        for (lesson, source) in side.index.registries {
            var registry = source, modified = false
            for (offset, item) in source.attachments.enumerated() {
                guard let pair = aliases[item.id], let path = side.index.entities[item.id]?.path else { continue }
                let winner = pair.confirmed
                if item.contentHash == pair.provisional.contentHash && item.storage == pair.provisional.storage
                    && item.additional.isEmpty && item.contentHash.additional.isEmpty
                    && item.storage.additional.isEmpty
                {
                    // Adopt the winning storage convention too. A local-only
                    // default threshold is not a conversion request.
                    var accepted = winner
                    accepted.relativePath = item.relativePath
                    registry.attachments[offset] = accepted
                    next.files[path] = pair.blob
                } else {
                    // A later L2 change owns its bytes even after L1 adopted
                    // a different attachment UUID on the server.
                    registry.attachments[offset].attachmentId = winner.id
                }
                modified = true
            }
            if modified {
                let path = side.index.registryPaths[lesson] ?? manifest.registryPath(lesson)
                next.files[path] = try objects.store(registry.encoded())
            }
        }
        for (id, pair) in aliases {
            let winner = pair.confirmed.id
            for folder in [
                manifest.stateRoot + "/time-overrides", manifest.stateRoot + "/entries",
                manifest.syncRoot + "/file-times",
            ] {
                let original = folder + "/" + id.vaultString + ".json"
                guard let data = next.files[original] else { continue }
                let destination = folder + "/" + winner.vaultString + ".json"
                guard next.files[destination] == nil else { throw VaultWire.error("entityId") }
                var fields = try VaultWire.fields(objects.readChecked(data, limit: budget.maxTextBytes))
                fields["entityId"] = .uuid(winner)
                next.files[destination] = try objects.store(VaultWire.encode(fields))
                next.files[original] = nil
            }
        }
        // Only unpublished L2 operations can have this provisional identity.
        // The immutable deletion ID and its observed registry stay unchanged.
        for deletion in side.index.tombstones.values {
            guard let pair = aliases[deletion.entityId] else { continue }
            var fields = deletion.fields
            fields["entityId"] = .uuid(pair.confirmed.id)
            let replaced = try VaultTombstone(fields: fields)
            next.files[deletion.path(in: manifest)] = nil
            next.files[replaced.path(in: manifest)] = try objects.store(replaced.encoded())
        }
        for (path, owner) in side.index.stateOwners where path.hasPrefix(manifest.stateRoot + "/review-events/") {
            guard let pair = aliases[owner], let data = next.files[path] else { continue }
            var fields = try VaultWire.fields(objects.readChecked(data, limit: budget.maxTextBytes))
            fields["subjectId"] = .uuid(pair.confirmed.id)
            next.files[path] = try objects.store(VaultWire.encode(fields))
        }
        return try VaultSide(snapshot: next, index: validate(next))
    }
}

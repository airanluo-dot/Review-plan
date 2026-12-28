import Foundation
import StudyCore

/// Preserve exact file-system instants separately from user time overrides.
/// This record is portable content metadata and never contains a local path.
private struct OriginalMoment: Codable {
    let schemaVersion: Int
    let entityId: UUID
    let modifiedSeconds: Int
    let modifiedNanos: Int

    init(id: UUID, value: FileMoment) {
        schemaVersion = 1
        entityId = id
        modifiedSeconds = value.seconds
        modifiedNanos = value.nanos
    }

    func value() throws -> FileMoment {
        // FileMoment deliberately only exposes its validated constructors. Its
        // archive is an integer pair, so no nanoseconds pass through Double.
        let encoded = try VaultWire.encode(["seconds": modifiedSeconds, "nanos": modifiedNanos])
        let moment = try JSONDecoder().decode(FileMoment.self, from: encoded)
        guard schemaVersion == 1, moment.isValid else { throw VaultWire.error("file-times") }
        return moment
    }
}

extension VaultFormat {
    private func moment(_ ref: VaultBlob) throws -> OriginalMoment {
        let data = try objects.readChecked(ref, limit: budget.maxTextBytes)
        try VaultWire.checkedJSON(data)
        let record = try JSONDecoder().decode(OriginalMoment.self, from: data)
        _ = try record.value()
        return record
    }

    func inspectMoments(_ snapshot: VaultSnapshot, index: inout VaultIndex) throws {
        let prefix = index.manifest.syncRoot + "/file-times/"
        for (path, ref) in snapshot.files where path.hasPrefix(prefix) {
            let id = try moment(ref).entityId
            guard String(path.dropFirst(prefix.count)).lowercased() == id.vaultString + ".json",
                index.fileTimePaths[id] == nil,
                let owner = index.entities[id], owner.kind == "attachment" || owner.kind == "module"
            else { throw ContentError(path, "文件原始时间未对应到当前的模块或附件。") }
            index.fileTimePaths[id] = path
        }
    }

    func fileTimes(in snapshot: VaultSnapshot) throws -> [UUID: FileMoment] {
        let prefix = try snapshot.manifest(using: objects).syncRoot + "/file-times/"
        var values = [UUID: FileMoment]()
        for (path, blob) in snapshot.files where path.hasPrefix(prefix) {
            let record = try moment(blob)
            guard String(path.dropFirst(prefix.count)).lowercased() == record.entityId.vaultString + ".json",
                values[record.entityId] == nil
            else { throw VaultWire.error("file-times") }
            values[record.entityId] = try record.value()
        }
        return values
    }

    func projectFileTimes(_ moments: [UUID: FileMoment], into snapshot: VaultSnapshot) throws -> VaultSnapshot {
        let prefix = try snapshot.manifest(using: objects).syncRoot + "/file-times/"
        var output = snapshot
        var remaining = moments
        for (path, blob) in snapshot.files where path.hasPrefix(prefix) {
            let old = try moment(blob)
            guard let replacement = remaining.removeValue(forKey: old.entityId) else {
                output.files[path] = nil
                continue
            }
            guard replacement.isValid else { throw VaultWire.error("file-times") }
            if try old.value() == replacement { continue }
            var fields = try VaultWire.fields(objects.readChecked(blob, limit: budget.maxTextBytes))
            fields["modifiedSeconds"] = .number(Decimal(replacement.seconds))
            fields["modifiedNanos"] = .number(Decimal(replacement.nanos))
            output.files[path] = try objects.store(VaultWire.encode(fields))
        }
        for (id, value) in remaining {
            guard value.isValid else { throw VaultWire.error("file-times") }
            output.files[prefix + id.vaultString + ".json"] =
                try objects.store(VaultWire.encode(OriginalMoment(id: id, value: value)))
        }
        return output
    }
}

extension VaultFormat {
    /// The integer seconds/nanoseconds pair belongs to one version and must
    /// never be spliced. Other keys are protocol extensions with independent
    /// three-way semantics, including conflict handling on simultaneous edits.
    func mergedFileMoment(
        _ id: UUID, path: String, inputs: VaultInputs, resultingBlob: VaultBlob?, preferred: VaultChoice?
    ) throws -> VaultBlob? {
        func entry(_ side: VaultSide?) -> VaultBlob? {
            guard let side, let path = side.index.fileTimePaths[id] else { return nil }
            return side.snapshot.files[path]
        }
        func fields(_ ref: VaultBlob) throws -> VaultFields {
            try VaultWire.fields(objects.readChecked(ref, limit: budget.maxTextBytes))
        }
        let base = entry(inputs.base), local = entry(inputs.local), remote = entry(inputs.remote)
        if local == remote || local == base { return remote }
        if remote == base { return local }
        do {
            guard let local, let remote else {
                return try vaultChoose(base, local, remote, reason: "一方移除了另一方修改的原始时间。", preferred: preferred)
            }
            let known: Set<String> = ["schemaVersion", "entityId", "modifiedSeconds", "modifiedNanos"]
            let old = try base.map(fields) ?? [:]
            let left = try fields(local), right = try fields(remote)
            let combined = try combiningFields(
                old.filter { !known.contains($0.key) }, left.filter { !known.contains($0.key) },
                right.filter { !known.contains($0.key) }, preferred: preferred)
            let previousTime = try base.map { try moment($0).value() }
            let first = try moment(local).value(), second = try moment(remote).value()
            let source: VaultFields
            if first == second || first == previousTime {
                source = right
            } else if second == previousTime {
                source = left
            } else if resultingBlob == inputs.local.index.entities[id]?.blob,
                resultingBlob != inputs.remote.index.entities[id]?.blob
            {
                source = left
            } else {
                // Preserve the remote provenance when neither source uniquely
                // supplies the bytes. Never select by which clock is later.
                source = right
            }
            let merged = VaultWire.combine(combined, source.filter { known.contains($0.key) })
            if merged == right { return remote }
            if merged == left { return local }
            return try objects.store(VaultWire.encode(merged))
        } catch var overlap as VaultOverlap {
            overlap.path = path
            throw overlap
        }
    }
}

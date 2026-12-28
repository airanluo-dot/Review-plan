import Foundation
import StudyCore

extension VaultFormat {
    func inspectInbox(_ snapshot: VaultSnapshot, index: inout VaultIndex, enforcingLifecycle: Bool) throws {
        let manifest = index.manifest
        let inbox = manifest.inboxRoot + "/", receipts = manifest.syncRoot + "/intake/"
        var arrivals = Set<String>()
        var targets = Set<UUID>()
        var promotions = Set<UUID>()
        for (path, blob) in snapshot.files where path.hasPrefix(inbox) || path.hasPrefix(receipts) {
            let claim = path.hasPrefix(inbox)
            if claim {
                let parts = path.dropFirst(inbox.count).split(separator: "/")
                if parts.count != 2 || UUID(uuidString: String(parts[0])) == nil || parts[1] != "intake.json" {
                    index.rawInbox[path] = blob
                    continue
                }
            }
            if claim { try index.accountParsed(blob.size, budget: budget) }
            let intake = try VaultIntake.decode(objects.readChecked(blob, limit: budget.maxTextBytes))
            guard intake.vaultId == manifest.vaultId, intake.path(in: manifest) == path,
                index.intakePaths[intake.id] == nil, index.operationPaths[intake.id] == nil,
                index.entities[intake.id] == nil, intake.id != manifest.vaultId,
                intake.sourceCommit.contains(where: { $0 != "0" })
            else { throw ContentError(path, "收件箱的领取和已导入状态矛盾或来源不明。请先核对云端版本。") }
            index.intakePaths[intake.id] = path
            index.intakeBlobs[intake.id] = blob
            index.historyRequirements[intake.sourceCommit, default: []].insert(VaultManifest.path)
            index.historyExclusions[intake.sourceCommit, default: []].formUnion([
                inbox + intake.id.vaultString + "/intake.json", receipts + intake.id.vaultString + ".json",
            ])
            for source in intake.sourceEntries {
                guard source.originalPath.hasPrefix(inbox),
                    !Self.reservedInboxPath(source.originalPath, root: inbox),
                    source.byteLength > 0, source.byteLength <= budget.maxBlobBytes,
                    arrivals.insert(intake.sourceCommit + "/" + ContentPath.key(source.originalPath)).inserted
                else { throw ContentError(path, "领取记录不是未领取原件，或同一到达项存在多份回执。") }
                let claimed = intake.sourcePath(source, in: manifest)
                try ContentPath.validate(claimed)
                if claim {
                    guard snapshot.files[claimed] == source.blob else {
                        throw ContentError(path, "领取后的原件已被替换或移除，已暂停导入。")
                    }
                } else if snapshot.files[claimed] != nil {
                    throw ContentError(path, "同一到达项已导入，原领取位置却仍存在文件。请先核对版本。")
                }
                index.historyRequirements[intake.sourceCommit, default: []].insert(source.originalPath)
                index.referenceCount += 1
            }
            if claim {
                index.claims[intake.id] = intake
            } else {
                guard let promotion = intake.promotionId, promotions.insert(promotion).inserted,
                    promotion != intake.id, index.operationPaths[promotion] == nil, index.entities[promotion] == nil
                else {
                    throw VaultWire.error("promotionId")
                }
                let destinations = intake.entityMap
                for mapping in destinations {
                    let subject = VaultSubject(kind: mapping.entityKind, id: mapping.entityId)
                    guard targets.insert(mapping.entityId).inserted,
                        !enforcingLifecycle || index.subjectPaths[subject] != nil
                            || index.openDeletes[subject] != nil
                    else { throw ContentError(path, "回执中的目标已改变身份，或者多个回执使用同一新编号。") }
                    index.referenceCount += 1
                }
                index.receipts[intake.id] = intake
            }
        }
        for claim in index.claims.values {
            for entry in claim.sourceEntries { index.rawInbox[claim.sourcePath(entry, in: manifest)] = nil }
        }
        for path in index.rawInbox.keys where Self.reservedInboxPath(path, root: inbox) {
            throw ContentError(path, "已领取区域中有无法归属的原件。请核对领取记录与原件。")
        }
    }

    private static func reservedInboxPath(_ path: String, root: String) -> Bool {
        let parts = path.dropFirst(root.count).split(separator: "/")
        return parts.count >= 2 && UUID(uuidString: String(parts[0])) != nil
            && (parts[1] == "intake.json" || parts[1] == "original")
    }

    /// A lost response or competing edit can only be recognized by the exact
    /// source commit and paths, never by a global hash of the file contents.
    public func claim(
        snapshot: VaultSnapshot, sourceCommit: String, paths: [String], intakeID: UUID = UUID(),
        expected: [String: VaultBlob]? = nil
    ) throws -> VaultIntakeChange {
        let index = try validate(snapshot)
        let manifest = index.manifest
        guard !paths.isEmpty, Set(paths).count == paths.count, VaultWire.gitOID(sourceCommit) else {
            throw VaultWire.error("sourceEntries")
        }
        let pathSet = Set(paths)
        for known in Array(index.claims.values) + Array(index.receipts.values) {
            let identical =
                known.sourceCommit == sourceCommit && Set(known.sourceEntries.map(\.originalPath)) == pathSet
                && (expected == nil || known.sourceEntries.allSatisfy({ expected?[$0.originalPath] == $0.blob }))
            if identical { return .init(snapshot: snapshot, intake: known, lfsSources: [:]) }
            guard known.id != intakeID else { throw VaultWire.error("intakeId") }
        }
        let entries = try paths.sorted().map { path -> VaultSourceEntry in
            guard let ref = index.rawInbox[path], ref.size > 0, expected == nil || expected?[path] == ref,
                ContentPath.attachmentTypes.contains((path as NSString).pathExtension.lowercased()),
                !path.dropFirst(manifest.inboxRoot.count + 1).components(separatedBy: "/").contains(
                    where: ContentPath.ignored)
            else { throw ContentError(path, "原件版本已变化、已被领取，或文件类型不支持。请刷新后重试。") }
            let relative = "original/" + path.dropFirst(manifest.inboxRoot.count + 1)
            return .init(
                originalPath: path, claimedRelativePath: String(relative), gitBlobOid: ref.oid, byteLength: ref.size
            )
        }
        let intake = VaultIntake(
            vaultId: manifest.vaultId, intakeId: intakeID, status: "claimed",
            sourceCommit: sourceCommit, sourceEntries: entries)
        var next = snapshot
        for entry in entries {
            let target = intake.sourcePath(entry, in: manifest)
            guard next.files[target] == nil else { throw VaultWire.error("claimedRelativePath") }
            next.files[entry.originalPath] = nil
            next.files[target] = entry.blob
        }
        next.files[intake.path(in: manifest)] = try objects.store(intake.encoded())
        _ = try validate(next)
        return .init(snapshot: next, intake: intake, lfsSources: [:])
    }
}
